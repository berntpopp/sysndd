# api/functions/external-proxy-clinvar-traits.R
#
# Helper function to enrich gnomAD ClinVar variant records with disease condition
# and ontology associations (MONDO, OMIM) retrieved in bulk from NCBI ClinVar
# E-utilities (esummary).
#
# Extracted into a dedicated module to adhere to AGENTS.md (< 600 lines) and
# ensure fail-open resilience: if NCBI E-utilities is unavailable, variants are
# returned without condition enrichment rather than failing the API request.

require(httr2)
require(jsonlite)

#' Canonical label for uninformative or placeholder ClinVar conditions
CANONICAL_NOT_PROVIDED_CONDITION <- "Not provided"

#' Check whether a condition string is an uninformative placeholder
#'
#' Matches variations such as "not provided", "not specified", "see cases",
#' "not reported", "unknown", "unspecified", "none", "-", ".", or empty strings.
#'
#' @param name Character condition string
#' @return Logical TRUE if name is a placeholder, FALSE if it is an informative condition
#' @export
is_clinvar_placeholder_trait <- function(name) {
  if (is.null(name) || is.na(name)) return(TRUE)
  cleaned <- trimws(as.character(name))
  if (!nzchar(cleaned) || identical(cleaned, "NA")) return(TRUE)
  grepl(
    "^(not\\s*(provided|specified|reported)|see\\s*cases|unknown|unspecified|none|[.\\-])$",
    cleaned,
    ignore.case = TRUE
  )
}

#' Normalize a ClinVar condition string
#'
#' Replaces non-informative placeholder strings with CANONICAL_NOT_PROVIDED_CONDITION.
#'
#' @param name Character condition string
#' @return Normalized condition string
#' @export
normalize_clinvar_trait_name <- function(name) {
  if (is_clinvar_placeholder_trait(name)) {
    return(CANONICAL_NOT_PROVIDED_CONDITION)
  }
  trimws(as.character(name))
}

#' Enrich a list of ClinVar variants with condition traits from NCBI E-utilities
#'
#' @param variants List of variant objects returned by gnomAD ClinVar proxy
#' @return The variants list with conditions, mondo_ids, and omim_ids injected.
#'   Attribute `conditions_status` is set when some variants were not looked up:
#'   "truncated" (more ids than the cap) or "partial" (a lookup failed).
#' @export
enrich_variants_with_clinvar_traits <- function(variants) {
  if (is.null(variants) || length(variants) == 0) {
    return(variants %||% list())
  }

  tryCatch(
    {
      vids <- vapply(variants, function(v) {
        as.character(v$clinvar_variation_id %||% "")
      }, character(1))

      valid_mask <- nzchar(vids) & vids != "NA" & vids != "0"
      unique_vids <- unique(vids[valid_mask])

      if (length(unique_vids) == 0) {
        return(lapply(variants, function(v) {
          v$conditions <- v$conditions %||% list()
          v$mondo_ids <- v$mondo_ids %||% list()
          v$omim_ids <- v$omim_ids %||% list()
          v
        }))
      }

      status <- "complete"

      # Cap at 1000 IDs to avoid excessive latency on extreme outlier genes
      if (length(unique_vids) > 1000) {
        status <- "truncated"
        unique_vids <- unique_vids[seq_len(1000)]
      }

      # Chunk into batches of up to 400 IDs
      chunk_size <- 400L
      chunks <- split(unique_vids, ceiling(seq_along(unique_vids) / chunk_size))

      trait_map <- list()
      budget <- external_proxy_budget("ncbi_clinvar")

      for (chunk in chunks) {
        chunk_str <- paste(chunk, collapse = ",")
        url <- paste0(
          "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/esummary.fcgi?db=clinvar&id=",
          chunk_str,
          "&retmode=json&tool=sysndd"
        )

        api_key <- Sys.getenv("NCBI_API_KEY", "")
        if (nzchar(api_key)) {
          url <- paste0(url, "&api_key=", api_key)
        }

        req <- request(url) %>%
          req_timeout(budget$timeout_seconds) %>%
          req_retry(
            max_tries = budget$max_tries,
            max_seconds = budget$max_seconds,
            backoff = ~ 2^.x,
            is_transient = ~ resp_status(.x) %in% c(429, 503, 504)
          ) %>%
          req_user_agent("SysNDD/1.0 (https://sysndd.dbmr.unibe.ch)") %>%
          req_error(is_error = ~FALSE)

        # No answer at all (timeout, connection refused): the next batch would
        # wait just as long, so stop here.
        resp <- tryCatch(req_perform(req), error = function(e) NULL)
        if (is.null(resp)) {
          status <- "partial"
          break
        }
        # An unusable answer only costs its own batch.
        doc <- tryCatch(
          if (resp_status(resp) == 200) resp_body_json(resp),
          error = function(e) NULL
        )
        if (is.null(doc$result)) {
          status <- "partial"
          next
        }
        uids <- doc$result$uids %||% list()

        for (uid in uids) {
          uid_str <- as.character(uid)
          entry <- doc$result[[uid_str]]
          if (is.null(entry)) {
            next
          }

          trait_sets <- list(
            entry$germline_classification$trait_set,
            entry$clinical_impact_classification$trait_set,
            entry$oncogenicity_classification$trait_set
          )

          cond_names <- character(0)
          mondo_set <- character(0)
          omim_set <- character(0)

          for (t_set in trait_sets) {
            if (is.null(t_set) || length(t_set) == 0) next
            for (trait in t_set) {
              name <- trimws(as.character(trait$trait_name %||% ""))
              if (nzchar(name)) {
                norm_name <- normalize_clinvar_trait_name(name)
                cond_names <- c(cond_names, norm_name)
              }
              xrefs <- trait$trait_xrefs %||% list()
              for (xref in xrefs) {
                db_src <- toupper(as.character(xref$db_source %||% ""))
                db_id <- as.character(xref$db_id %||% "")
                if (identical(db_src, "MONDO") && nzchar(db_id)) {
                  mondo_set <- c(mondo_set, db_id)
                } else if (identical(db_src, "OMIM") && nzchar(db_id)) {
                  omim_set <- c(omim_set, db_id)
                }
              }
            }
          }

          unique_conds <- unique(cond_names)
          if (length(unique_conds) > 1 && CANONICAL_NOT_PROVIDED_CONDITION %in% unique_conds) {
            unique_conds <- c(
              setdiff(unique_conds, CANONICAL_NOT_PROVIDED_CONDITION),
              CANONICAL_NOT_PROVIDED_CONDITION
            )
          }

          trait_map[[uid_str]] <- list(
            conditions = as.list(unique_conds),
            mondo_ids = as.list(unique(mondo_set)),
            omim_ids = as.list(unique(omim_set))
          )
        }
      }

      # Inject traits back into variant objects
      enriched <- lapply(variants, function(v) {
        vid <- as.character(v$clinvar_variation_id %||% "")
        info <- trait_map[[vid]]
        v$conditions <- if (!is.null(info$conditions)) info$conditions else list()
        v$mondo_ids <- if (!is.null(info$mondo_ids)) info$mondo_ids else list()
        v$omim_ids <- if (!is.null(info$omim_ids)) info$omim_ids else list()
        v
      })
      if (!identical(status, "complete")) {
        attr(enriched, "conditions_status") <- status
      }
      enriched
    },
    error = function(e) {
      message(paste0("[external-proxy] ClinVar traits enrichment fallback: ", conditionMessage(e)))
      unenriched <- lapply(variants, function(v) {
        v$conditions <- v$conditions %||% list()
        v$mondo_ids <- v$mondo_ids %||% list()
        v$omim_ids <- v$omim_ids %||% list()
        v
      })
      attr(unenriched, "conditions_status") <- "partial"
      unenriched
    }
  )
}
