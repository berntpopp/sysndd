# functions/import-guards.R
#
# Shared protection for importers that replace a whole table or a cached source
# file with what an upstream just served.
#
# - import_download_file(): a source file gets its final (cached) name only
#   after its content passed validation, so an error page or a truncated body
#   can never be picked up later as "the newest file".
# - import_require_rows(): refuses a source or a replacement table that is far
#   smaller than expected, with one operator override per dataset.

# Lowest plausible number of data lines per source. Real releases are well above
# (HGNC ~45k, mim2gene ~29k, genemap2 ~18k, phenotype.hpoa ~250k,
# phenotype_to_genes ~1M, MONDO ~30k terms).
IMPORT_ROW_FLOORS <- c(
  hgnc = 35000,
  genemap2 = 10000,
  mim2gene = 20000,
  phenotype_hpoa = 100000,
  phenotype_to_genes = 200000,
  mondo_terms = 15000,
  mondo_sssom = 5000,
  mondo_sssom_full = 20000
)

# A table replacement may lose at most this share of the rows it replaces.
IMPORT_MIN_KEPT_SHARE <- 0.8

#' Smallest acceptable row count for a dataset
#'
#' `IMPORT_MIN_ROWS_<DATASET>` replaces both the built-in floor and the
#' comparison with the current table, for the rare case that a source legitimately
#' shrank.
#'
#' @param dataset Dataset name, e.g. "hgnc".
#' @param current_rows Rows in the table about to be replaced (0 for files).
#' @return Number.
import_min_rows <- function(dataset, current_rows = 0) {
  override <- suppressWarnings(as.numeric(
    Sys.getenv(paste0("IMPORT_MIN_ROWS_", toupper(dataset)), "")
  ))
  if (!is.na(override) && override >= 0) {
    # Zero rows is never a usable import, whatever the operator set.
    return(max(1, override))
  }
  floor_rows <- if (dataset %in% names(IMPORT_ROW_FLOORS)) IMPORT_ROW_FLOORS[[dataset]] else 1
  max(1, floor_rows, ceiling(as.numeric(current_rows) * IMPORT_MIN_KEPT_SHARE))
}

#' Stop when a dataset has implausibly few rows
#'
#' @inheritParams import_min_rows
#' @param rows Rows about to be imported.
#' @return `rows`, invisibly.
import_require_rows <- function(dataset, rows, current_rows = 0) {
  min_rows <- import_min_rows(dataset, current_rows)
  if (rows < min_rows) {
    stop(sprintf(
      paste0(
        "%s import refused: got %d rows, expected at least %d%s. Nothing was replaced. ",
        "If the source really shrank, set IMPORT_MIN_ROWS_%s and run the import again."
      ),
      dataset, as.integer(rows), as.integer(min_rows),
      if (current_rows > 0) sprintf(" (the table holds %d)", as.integer(current_rows)) else "",
      toupper(dataset)
    ), call. = FALSE)
  }
  invisible(rows)
}

#' Check a "#"-commented, tab-separated source file
#'
#' @param path File path.
#' @param dataset Dataset name for the row floor.
#' @param min_columns Tabs-separated columns every sampled data line must have.
#' @param pattern Optional regular expression at least one line must match.
import_validate_table_file <- function(path, dataset, min_columns, pattern = NULL) {
  lines <- readLines(path, warn = FALSE)
  if (!is.null(pattern) && !any(grepl(pattern, lines, perl = TRUE, useBytes = TRUE))) {
    stop(sprintf("%s download is not the expected file (no line matches '%s')", dataset, pattern),
         call. = FALSE)
  }
  lines <- lines[nzchar(lines) & !startsWith(lines, "#")]
  n_columns <- lengths(regmatches(head(lines, 100), gregexpr("\t", head(lines, 100), fixed = TRUE))) + 1L
  if (length(n_columns) == 0 || min(n_columns) < min_columns) {
    stop(sprintf("%s download is not a table with at least %d columns", dataset, min_columns),
         call. = FALSE)
  }
  import_require_rows(dataset, length(lines))
  invisible(TRUE)
}

#' Download a source file, validate it, then give it its final name
#'
#' @param url Source URL. Never logged: OMIM's contains the download key.
#' @param output_file Final path.
#' @param label Name used in messages, e.g. "genemap2.txt".
#' @param provider Budget name (`EXTERNAL_PROXY_<PROVIDER>_*`).
#' @param validate_fn Called with the path of the downloaded file; stops when the
#'   content is not usable.
#' @param default_timeout,default_max,default_tries Budget defaults for this file.
#' @param headers Named list of request headers (conditional GET).
#' @return The httr2 response. With status 304 no file is written.
import_download_file <- function(url, output_file, label, provider,
                                 validate_fn = function(path) invisible(TRUE),
                                 default_timeout = 120, default_max = 300, default_tries = 3L,
                                 headers = list()) {
  output_dir <- dirname(output_file)
  if (!dir.exists(output_dir)) {
    dir.create(output_dir, recursive = TRUE)
  }
  # Batch job: the per-request ceiling of public endpoints does not apply.
  if (exists("external_proxy_request_reset", mode = "function")) {
    external_proxy_request_reset()
  }
  budget <- external_proxy_budget(
    provider,
    default_timeout = default_timeout,
    default_max = default_max,
    default_tries = default_tries
  )

  request <- httr2::request(url) |>
    httr2::req_retry(
      max_tries = budget$max_tries,
      max_seconds = budget$max_seconds,
      is_transient = ~ httr2::resp_status(.x) %in% c(429L, 500L, 502L, 503L, 504L)
    ) |>
    httr2::req_timeout(budget$timeout_seconds) |>
    httr2::req_error(is_error = ~FALSE)
  if (length(headers) > 0) {
    request <- httr2::req_headers(request, !!!headers)
  }

  response <- httr2::req_perform(request)
  status <- httr2::resp_status(response)
  if (status == 304L) {
    return(invisible(response))
  }
  if (status != 200L) {
    stop(sprintf("Failed to download %s: HTTP %d", label, status), call. = FALSE)
  }

  # Same directory, so the rename is atomic; the ".part" name does not match the
  # "<basename>.<date>" pattern of the file cache.
  part_file <- tempfile(pattern = ".part-", tmpdir = output_dir)
  on.exit(unlink(part_file), add = TRUE)
  writeBin(httr2::resp_body_raw(response), part_file)
  validate_fn(part_file)
  if (!file.rename(part_file, output_file)) {
    stop(sprintf("Could not store %s as %s", label, output_file), call. = FALSE)
  }
  message(sprintf("[import] Downloaded %s to %s", label, output_file))
  invisible(response)
}
