# functions/review-write-payload.R
#
# Pure parsing of the ontology part of a review save: the phenotype and
# variation terms, and the per-term provenance actions. No SQL and no side
# effects. The review write service and entity creation share it, so both have
# one definition of a well-formed payload.

review_write_assert_raw_ontology_fields <- function(terms, id_field) {
  if (is.null(terms) || length(terms) == 0L) {
    return(invisible(TRUE))
  }

  assert_row <- function(row) {
    row_names <- names(row)
    uses_tag <- "value" %in% row_names
    id_value <- if (uses_tag) row$value else row[[id_field]]
    if (is.null(id_value) ||
        (is.list(id_value) && any(vapply(id_value, is.null, logical(1))))) {
      stop_for_bad_request(paste0(id_field, " must be a non-blank ontology identifier."))
    }

    if (!uses_tag && "modifier_id" %in% row_names) {
      modifier_value <- row$modifier_id
      if (is.null(modifier_value) ||
          (is.list(modifier_value) && any(vapply(modifier_value, is.null, logical(1))))) {
        stop_for_bad_request(paste0("modifier_id for ", id_field, " must be an integer."))
      }
    }

    invisible(TRUE)
  }

  if (is.data.frame(terms)) {
    assert_row(terms)
  } else if (is.list(terms)) {
    term_names <- names(terms)
    is_row <- !is.null(term_names) &&
      any(c("value", id_field, "modifier_id") %in% term_names)
    if (is_row) {
      assert_row(terms)
    } else {
      lapply(terms, function(term) {
        if (is.list(term) || is.data.frame(term)) {
          assert_row(term)
        }
        invisible(TRUE)
      })
    }
  }

  invisible(TRUE)
}

review_write_empty_terms <- function(id_field) {
  out <- tibble::tibble(modifier_id = integer())
  out[[id_field]] <- character()
  dplyr::select(out, dplyr::all_of(c(id_field, "modifier_id")))
}

review_write_normalize_ontology <- function(terms, id_field) {
  if (is.null(terms) || length(terms) == 0L) {
    return(review_write_empty_terms(id_field))
  }

  review_write_assert_raw_ontology_fields(terms, id_field)
  terms <- tibble::as_tibble(terms)
  if (nrow(terms) == 0L) {
    return(review_write_empty_terms(id_field))
  }

  if ("value" %in% names(terms)) {
    value <- as.character(terms$value)
    separator <- regexpr("-", value, fixed = TRUE)
    modifier <- ifelse(separator > 0L, substr(value, 1L, separator - 1L), NA_character_)
    ontology_id <- ifelse(separator > 0L, substr(value, separator + 1L, nchar(value)), NA_character_)
  } else {
    if (!id_field %in% names(terms) || !"modifier_id" %in% names(terms)) {
      stop_for_bad_request(
        paste0("Each ontology row requires ", id_field, " and modifier_id.")
      )
    }
    ontology_id <- as.character(terms[[id_field]])
    modifier <- terms$modifier_id
  }

  ontology_id <- trimws(ontology_id)
  if (any(is.na(ontology_id) | !nzchar(ontology_id))) {
    stop_for_bad_request(paste0(id_field, " must be a non-blank ontology identifier."))
  }

  modifier_id <- suppressWarnings(as.integer(trimws(as.character(modifier))))
  if (any(is.na(modifier_id))) {
    stop_for_bad_request(paste0("modifier_id for ", id_field, " must be an integer."))
  }

  out <- tibble::tibble(modifier_id = modifier_id)
  out[[id_field]] <- ontology_id
  # The connect tables store each term once, so a repeated term is one term.
  dplyr::distinct(dplyr::select(out, dplyr::all_of(c(id_field, "modifier_id"))))
}

# --- Variation-ontology provenance actions ---------------------------------
#
# review_write_normalize_ontology() above deliberately reduces each submitted
# term to exactly (vario_id, modifier_id): it is shared with the phenotype path
# (which has no provenance) and its two-column output is the connect-table write
# payload. Widening it would push an unused column into that write and break its
# existing contract.
#
# So the provenance action is read from the RAW submission instead, before
# normalization, by the extractor below. It returns a separate table that only
# the reconciliation consumes; the curated-write payload is unchanged.

#' Zero-row provenance-action table with the exact column contract
#'
#' @keywords internal
review_write_empty_provenance_actions <- function() {
  tibble::tibble(
    vario_id          = character(),
    modifier_id       = integer(),
    provenance_action = character()
  )
}

#' Normalize a raw variation-ontology payload to a list of records
#'
#' The three prefill-and-resubmit frontend surfaces differ, and Plumber's body
#' parser uses jsonlite with `simplifyVector = TRUE`, so the payload arrives as
#' any of: NULL, `list()`, one un-nested record, a list of records, or a
#' data.frame (a uniform JSON array of objects simplifies to exactly that).
#'
#' The data.frame case is the trap: iterating a data.frame walks its COLUMNS
#' (atomic vectors), so `vapply(payload, function(x) x$vario_id, ...)` dies with
#' "$ operator is invalid for atomic vectors" -- see the
#' async-job-force-apply-payload.R note in AGENTS.md. Shape is therefore
#' normalized before any field is touched.
#'
#' @keywords internal
review_write_provenance_records <- function(variation_ontology) {
  if (is.null(variation_ontology) || length(variation_ontology) == 0L) {
    return(list())
  }

  if (is.data.frame(variation_ontology)) {
    return(lapply(
      seq_len(nrow(variation_ontology)),
      function(index) as.list(variation_ontology[index, , drop = FALSE])
    ))
  }

  if (!is.list(variation_ontology)) {
    # A bare vector carries no field names; review_write_normalize_ontology()
    # rejects that shape with a 400, so degrade quietly here.
    return(list())
  }

  record_fields <- c("value", "vario_id", "modifier_id", "provenance_action")
  payload_names <- names(variation_ontology)
  if (!is.null(payload_names) && any(record_fields %in% payload_names)) {
    return(list(variation_ontology))
  }

  variation_ontology
}

#' Read one scalar character field out of a single raw record
#'
#' @keywords internal
review_write_provenance_field <- function(record, field) {
  if (!is.list(record) && !is.data.frame(record)) {
    return(NA_character_)
  }
  if (!field %in% names(record)) {
    return(NA_character_)
  }

  value <- record[[field]]
  if (is.null(value) || length(value) == 0L) {
    return(NA_character_)
  }

  value <- as.character(value[[1L]])
  if (length(value) != 1L || is.na(value)) {
    return(NA_character_)
  }
  value
}

#' Extract per-term provenance actions from the RAW submitted payload
#'
#' Handles every raw shape the payload actually arrives in (see
#' review_write_provenance_records()). A `value` tag
#' `"<modifier_id>-<vario_id>"` is split on the FIRST "-" only -- mirroring the
#' normalizer's own `regexpr("-", value, fixed = TRUE)` approach -- because a
#' VariO id can itself contain a hyphen and numeric coercion of the ontology
#' half is the #600 bug (see app/src/utils/ontologyTags.ts).
#'
#' Rows whose identity is unusable (blank vario_id, non-integer modifier_id) are
#' DROPPED rather than raising: this is a best-effort projection of the payload
#' used only as a lookup keyed by identity, and review_write_normalize_ontology()
#' owns the client-visible 400 for a genuinely malformed submission.
#'
#' Rows with no action are still returned, with `provenance_action = NA`, so the
#' result is a faithful, debuggable projection of the submitted set. Missing,
#' NULL, NA and blank actions all become NA_character_ -- never "confirm".
#' Whitespace is trimmed (consistent with this file's other identifier
#' handling), but case is NOT folded: only the exact string "confirm" confirms,
#' and any other value falls through to "no action" (fail-closed).
#'
#' @param variation_ontology Raw submitted variation-ontology payload.
#' @return Tibble(vario_id character, modifier_id integer,
#'   provenance_action character).
#' @export
review_write_extract_provenance_actions <- function(variation_ontology) {
  records <- review_write_provenance_records(variation_ontology)
  if (length(records) == 0L) {
    return(review_write_empty_provenance_actions())
  }

  parsed <- lapply(records, function(record) {
    tag <- review_write_provenance_field(record, "value")
    if (!is.na(tag)) {
      separator <- regexpr("-", tag, fixed = TRUE)
      if (separator > 0L) {
        modifier <- substr(tag, 1L, separator - 1L)
        ontology_id <- substr(tag, separator + 1L, nchar(tag))
      } else {
        modifier <- NA_character_
        ontology_id <- NA_character_
      }
    } else {
      ontology_id <- review_write_provenance_field(record, "vario_id")
      modifier <- review_write_provenance_field(record, "modifier_id")
    }

    action <- review_write_provenance_field(record, "provenance_action")
    if (!is.na(action)) {
      action <- trimws(action)
      if (!nzchar(action)) {
        action <- NA_character_
      }
    }

    list(
      vario_id = if (is.na(ontology_id)) NA_character_ else trimws(ontology_id),
      modifier_id = suppressWarnings(as.integer(trimws(as.character(modifier)))),
      provenance_action = action
    )
  })

  out <- tibble::tibble(
    vario_id          = vapply(parsed, function(row) row$vario_id, character(1)),
    modifier_id       = vapply(parsed, function(row) row$modifier_id, integer(1)),
    provenance_action = vapply(parsed, function(row) row$provenance_action, character(1))
  )

  usable <- !is.na(out$vario_id) & nzchar(out$vario_id) & !is.na(out$modifier_id)
  out[usable, , drop = FALSE]
}
