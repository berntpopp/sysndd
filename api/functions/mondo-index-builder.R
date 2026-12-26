# functions/mondo-index-builder.R
# MONDO cross-ontology index builder: CURIE normalization, SSSOM/OBO parsing,
# xref merge, and DB write-path for mondo_term + mondo_xref tables.

require(dplyr)
require(readr)
require(tibble)

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

MONDO_TARGET_ALLOWLIST <- c(
  "MONDO", "Orphanet", "OMIM", "DOID", "UMLS", "MedGen", "NCIT", "GARD", "EFO"
)

MONDO_PREDICATE_RANK <- c(
  exactMatch   = 0L,
  equivalentTo = 1L,
  closeMatch   = 2L,
  narrowMatch  = 3L,
  broadMatch   = 4L,
  xref         = 5L
)

# NOTE (correction #7): OMIMPS is deliberately absent — phenotypic-series ids
# must NOT canonicalize to OMIM (they would mislink to an OMIM entry page).
# An unmapped prefix stays as-is and is dropped downstream (not in allowlist).
.MONDO_PREFIX_ALIASES <- c(
  ORPHANET = "Orphanet",
  ORPHA    = "Orphanet",
  MIM      = "OMIM",
  OMIM     = "OMIM",
  MEDGEN   = "MedGen",
  NCIT     = "NCIT",
  NCI      = "NCIT",
  GARD     = "GARD",
  EFO      = "EFO",
  DOID     = "DOID",
  UMLS     = "UMLS",
  UMLS_CUI = "UMLS",
  MONDO    = "MONDO"
)

# ---------------------------------------------------------------------------
# B1: CURIE normalization helpers
# ---------------------------------------------------------------------------

.MONDO_CURIE_PATTERN <- "^([A-Za-z][A-Za-z0-9_]*):(.+)$"

#' Extract and canonicalize the prefix of CURIEs
#'
#' @param curie Character vector of CURIEs such as "OMIM:618524".
#' @return Canonical prefixes; NA where the value is not a CURIE. An unknown
#'   prefix keeps its original casing.
#' @export
mondo_curie_prefix <- function(curie) {
  curie <- trimws(as.character(curie))
  prefix <- rep(NA_character_, length(curie))
  is_curie <- grepl(.MONDO_CURIE_PATTERN, curie)
  prefix[is_curie] <- sub(.MONDO_CURIE_PATTERN, "\\1", curie[is_curie])
  alias <- unname(.MONDO_PREFIX_ALIASES[toupper(prefix)])
  as.character(ifelse(is.na(alias), prefix, alias))
}

#' Normalize CURIEs to canonical prefix casing
#'
#' @param curie Character vector of CURIEs such as "ORPHANET:530983".
#' @return Normalized CURIEs (e.g., "Orphanet:530983"); NA where the value is
#'   not a CURIE.
#' @export
mondo_normalize_curie <- function(curie) {
  curie <- trimws(as.character(curie))
  prefix <- mondo_curie_prefix(curie)
  value <- rep(NA_character_, length(curie))
  is_curie <- !is.na(prefix)
  value[is_curie] <- paste0(prefix, ":", trimws(sub("^[^:]*:", "", curie)))[is_curie]
  value
}

# ---------------------------------------------------------------------------
# B2: SSSOM parser
# ---------------------------------------------------------------------------

#' Parse a MONDO SSSOM mapping text (multi-prefix)
#'
#' Reads tab-separated SSSOM text with comment lines starting with "#", then
#' normalizes CURIEs, maps predicates, and filters rows. Does NOT filter by
#' allowlist at this stage — the caller (merge or write) decides which prefixes
#' to keep.
#'
#' @param text Character. Full text of an SSSOM TSV file.
#' @return Tibble with columns: mondo_id, target_prefix, target_id, predicate,
#'   source, target_label.
#' @export
mondo_sssom_parse <- function(text) {
  # readr::read_tsv (backed by vroom) requires a binary or file connection;
  # textConnection() is text-mode and causes "can only read from a binary
  # connection". Strip comment lines first, then pass the filtered text as a
  # character vector via I() which vroom accepts.
  lines_all     <- strsplit(text, "\n", fixed = TRUE)[[1]]
  lines_data    <- lines_all[!grepl("^#", lines_all)]
  filtered_text <- paste(lines_data, collapse = "\n")

  tbl <- readr::read_tsv(
    I(filtered_text),
    col_types      = readr::cols(.default = "c"),
    show_col_types = FALSE
  )

  # Guard: ensure expected columns exist
  required <- c("subject_id", "predicate_id", "object_id")
  missing  <- setdiff(required, names(tbl))
  if (length(missing) > 0L) {
    stop("SSSOM text missing required columns: ", paste(missing, collapse = ", "))
  }

  # Map predicate_id to short name, without its namespace (e.g. "skos:", "owl:")
  predicate <- sub("^[a-zA-Z]+:", "", tbl$predicate_id)
  predicate[predicate %in% c("equivalentClass", "equivalentTo")] <- "equivalentTo"
  predicate[!predicate %in% names(MONDO_PREDICATE_RANK)] <- "xref"

  # Normalize object_id
  norm_id <- mondo_normalize_curie(tbl$object_id)
  prefix  <- mondo_curie_prefix(norm_id)

  target_label <- if ("object_label"         %in% names(tbl)) tbl$object_label         else NA_character_
  source       <- if ("mapping_justification" %in% names(tbl)) tbl$mapping_justification else NA_character_

  result <- tibble::tibble(
    mondo_id     = tbl$subject_id,
    target_prefix = prefix,
    target_id    = norm_id,
    predicate    = predicate,
    source       = source,
    target_label = target_label
  )

  # Drop rows where subject is not MONDO or prefix is NA / not resolvable
  result <- dplyr::filter(
    result,
    grepl("^MONDO:", mondo_id),
    !is.na(target_prefix)
  )

  result
}

# ---------------------------------------------------------------------------
# B3: OBO parser
# ---------------------------------------------------------------------------

#' Parse a MONDO OBO file text
#'
#' Extracts [Term] stanzas, their xrefs, and the release version from the header.
#'
#' @param text Character. The file's text, as one string or as its lines.
#' @return Named list with:
#'   \describe{
#'     \item{version}{Character release version string (e.g., "2026-05-05").}
#'     \item{terms}{Tibble: mondo_id, label, definition, is_obsolete, replaced_by.}
#'     \item{xrefs}{Tibble: mondo_id, target_prefix, target_id, predicate,
#'       origin, source, target_label.}
#'   }
#' @export
mondo_obo_parse <- function(text) {
  lines <- trimws(unlist(strsplit(text, "\n", fixed = TRUE), use.names = FALSE))

  version_line <- grep("^data-version:\\s*releases/.+$", lines, value = TRUE)[1]
  version <- trimws(sub("^data-version:\\s*releases/", "", version_line))

  # Number every stanza and keep the lines of [Term] stanzas.
  is_header <- startsWith(lines, "[")
  stanza <- cumsum(is_header)
  is_term <- lines[is_header] == "[Term]"
  in_term <- !is_header & stanza > 0
  in_term[in_term] <- is_term[stanza[in_term]]
  lines <- lines[in_term]
  stanza <- stanza[in_term]
  n_stanzas <- length(is_term)

  tag_lines <- function(tag) which(startsWith(lines, paste0(tag, ":")))
  tag_values <- function(at, tag) trimws(substring(lines[at], nchar(tag) + 2L))
  # One value per stanza; a repeated tag keeps its last value.
  stanza_values <- function(tag) {
    values <- rep(NA_character_, n_stanzas)
    at <- tag_lines(tag)
    values[stanza[at]] <- tag_values(at, tag)
    values
  }

  mondo_id <- stanza_values("id")
  keep <- which(grepl("^MONDO:\\d{7}$", mondo_id))

  # def: "text..." [refs]
  definition <- sub('^"', "", stanza_values("def"))
  definition <- trimws(sub('"\\s*\\[[^]]*\\]\\s*$', "", definition))

  terms_tbl <- tibble::tibble(
    mondo_id    = mondo_id[keep],
    label       = stanza_values("name")[keep],
    definition  = definition[keep],
    is_obsolete = as.integer(startsWith(stanza_values("is_obsolete")[keep], "true") %in% TRUE),
    replaced_by = mondo_normalize_curie(stanza_values("replaced_by")[keep])
  )

  # xref: CURIE {source="MONDO:equivalentTo", ...}
  at <- tag_lines("xref")
  at <- at[stanza[at] %in% keep]
  xref <- tag_values(at, "xref")
  target_id <- mondo_normalize_curie(sub("\\s*\\{[^}]*\\}", "", xref))
  target_prefix <- mondo_curie_prefix(target_id)
  equivalent <- grepl("^[^{]*\\{[^}]*MONDO:equivalentTo[^}]*\\}", xref)
  xrefs_tbl <- tibble::tibble(
    mondo_id      = mondo_id[stanza[at]],
    target_prefix = target_prefix,
    target_id     = target_id,
    predicate     = c("xref", "equivalentTo")[equivalent + 1L],
    origin        = "obo_xref",
    source        = NA_character_,
    target_label  = NA_character_
  )
  xrefs_tbl <- xrefs_tbl[target_prefix %in% MONDO_TARGET_ALLOWLIST, ]

  list(version = version, terms = terms_tbl, xrefs = xrefs_tbl)
}

#' Position of predicates in the strength order (unknown ones count as "xref")
#' @param predicate Character vector.
#' @return Integer vector; lower is stronger.
mondo_predicate_rank <- function(predicate) {
  rank <- unname(MONDO_PREDICATE_RANK[as.character(predicate)])
  rank[is.na(rank)] <- MONDO_PREDICATE_RANK[["xref"]]
  rank
}

# ---------------------------------------------------------------------------
# B4: Merge xrefs with predicate ranking
# ---------------------------------------------------------------------------

#' Merge OBO and SSSOM xrefs, picking the strongest predicate per triple
#'
#' @param obo_xrefs Tibble from mondo_obo_parse()$xrefs (with origin column).
#' @param sssom_xrefs Tibble from mondo_sssom_parse() (origin column optional).
#' @return Merged tibble with one row per (mondo_id, target_prefix, target_id),
#'   carrying the strongest predicate and coalesced target_label.
#' @export
mondo_merge_xrefs <- function(obo_xrefs, sssom_xrefs) {
  # Ensure sssom_xrefs has origin column
  if (!"origin" %in% names(sssom_xrefs)) {
    sssom_xrefs$origin <- "sssom"
  }

  all_xrefs <- dplyr::bind_rows(obo_xrefs, sssom_xrefs)
  if (nrow(all_xrefs) == 0L) return(all_xrefs)

  key <- paste(all_xrefs$mondo_id, all_xrefs$target_prefix, all_xrefs$target_id, sep = "\r")
  labelled <- which(!is.na(all_xrefs$target_label))
  first_label <- all_xrefs$target_label[labelled][match(key, key[labelled])]

  # Sorted by triple, strongest predicate first, so the first row of each triple
  # is the one to keep.
  sorted <- order(
    all_xrefs$mondo_id, all_xrefs$target_prefix, all_xrefs$target_id,
    mondo_predicate_rank(all_xrefs$predicate),
    method = "radix"
  )
  best <- sorted[!duplicated(key[sorted])]
  result <- all_xrefs[best, ]
  result$target_label <- first_label[best]
  result
}

# ---------------------------------------------------------------------------
# B5: Index write (DB write-path)
# ---------------------------------------------------------------------------

#' Batch-append a tibble to a DB table in chunks
#'
#' @param conn DBI connection.
#' @param table_name Character table name.
#' @param tbl Tibble to append.
#' @param max_rows Integer batch size (default 5000).
#' @return Invisibly NULL.
.mondo_batch_append <- function(conn, table_name, tbl, max_rows = 5000L) {
  if (nrow(tbl) == 0L) return(invisible(NULL))
  starts <- seq(1L, nrow(tbl), by = max_rows)
  for (s in starts) {
    e <- min(s + max_rows - 1L, nrow(tbl))
    DBI::dbAppendTable(conn, table_name, tbl[s:e, ])
  }
  invisible(NULL)
}

#' Write parsed MONDO terms and xrefs to the DB
#'
#' Must be called inside the caller's transaction. Deletes existing rows first
#' (DELETE, never TRUNCATE — TRUNCATE auto-commits and breaks rollback), and
#' refuses to do so for a release with implausibly few terms.
#'
#' @param conn DBI connection (already in a transaction).
#' @param parsed_obo List from mondo_obo_parse().
#' @param sssom_tbl Tibble from mondo_sssom_parse().
#' @param release_version Character release version string.
#' @param merged_xrefs Result of mondo_merge_xrefs() if the caller has it.
#' @return Invisibly NULL.
#' @export
mondo_index_write <- function(conn, parsed_obo, sssom_tbl, release_version,
                              merged_xrefs = mondo_merge_xrefs(parsed_obo$xrefs, sssom_tbl)) {
  terms <- parsed_obo$terms
  current_terms <- DBI::dbGetQuery(conn, "SELECT COUNT(*) AS n FROM mondo_term")$n[[1]]
  import_require_rows("mondo_terms", nrow(terms), as.numeric(current_terms))
  force(merged_xrefs)

  # Delete existing rows (NOT TRUNCATE — must be rollback-safe)
  DBI::dbExecute(conn, "DELETE FROM mondo_xref")
  DBI::dbExecute(conn, "DELETE FROM mondo_term")

  terms$release_version <- release_version
  .mondo_batch_append(conn, "mondo_term", terms)

  if (nrow(merged_xrefs) > 0L) {
    merged_xrefs$target_id_upper <- toupper(merged_xrefs$target_id)
    merged_xrefs$release_version <- release_version
    .mondo_batch_append(conn, "mondo_xref", merged_xrefs)
  }

  invisible(NULL)
}
