# functions/pubtator-functions.R
#### PubTator cache update orchestrator (durable worker)
#### HTTP client: pubtator-client.R. Page selection: pubtator-page-walk.R.
#### Parsing: pubtator-parser.R. Database writes: pubtator-store.R.

require(tidyverse)
require(jsonlite)
require(logger)
require(DBI)
log_threshold(INFO)

# Load the sibling modules if not already sourced (direct sourcing from tests).
# get_api_dir() comes from the test helpers; at runtime the working directory is
# api/ and bootstrap/load_modules.R has sourced everything already.
.pubtator_source_siblings <- function() {
  api_dir <- tryCatch(get_api_dir(), error = function(e) ".")
  siblings <- c(
    db_execute_query = "db-helpers.R",
    db_bulk_insert = "db-bulk-insert.R",
    pubtator_fetch_search_page = "pubtator-client.R",
    pubtator_walk_pages = "pubtator-page-walk.R",
    pubtator_parse_biocjson = "pubtator-parser.R",
    pubtator_store_update = "pubtator-store.R"
  )
  for (fn in names(siblings)) {
    path <- file.path(api_dir, "functions", siblings[[fn]])
    if (!exists(fn, mode = "function") && file.exists(path)) {
      source(path, local = FALSE)
    }
  }
}
.pubtator_source_siblings()

#' Update the PubTator cache for a query
#'
#' Runs in the durable worker and opens its own connection through
#' `async_job_db_connect()`. All PubTator requests happen before the write
#' transaction starts, so a slow or failing upstream holds no row locks.
#'
#' * Incremental run: fetches publications newer than the cached ones and fills
#'   the cache up to `max_pages`. If a page fails, the pages before it are kept,
#'   the watermark stops there, and the run reports a failure; the next run
#'   resumes at that page.
#' * Hard refresh (`do_full_update`): replaces the cached rows only if every
#'   page and every annotation batch was fetched. Otherwise nothing changes.
#'
#' @param query The PubTator query string
#' @param max_pages Number of result pages (10 publications each) to keep cached
#' @param do_full_update If TRUE, replace the existing cache
#' @param progress_fn Optional progress reporting function
#'
#' @return List with `success`, `query_id`, and `message`; after a write also
#'   `pages_cached`, `pages_total`, `publications_count`, `publications_added`.
#' @export
pubtator_db_update_async <- function(query, max_pages = 10,
                                     do_full_update = FALSE, progress_fn = NULL) {
  report_progress <- function(step, message, current = NULL, total = NULL) {
    if (is.function(progress_fn)) {
      tryCatch(progress_fn(step, message, current = current, total = total), error = function(e) NULL)
    }
  }
  failure <- function(message, query_id = NULL) {
    log_warn(skip_formatter(paste("PubTator update failed:", message)))
    list(success = FALSE, query_id = query_id, message = message)
  }

  replace <- isTRUE(as.logical(do_full_update))
  max_pages <- suppressWarnings(as.integer(max_pages))
  if (length(max_pages) != 1 || is.na(max_pages) || max_pages < 1L) {
    return(failure("max_pages must be a positive number"))
  }
  q_hash <- generate_query_hash(query)

  conn <- tryCatch(async_job_db_connect(), error = function(e) e)
  if (inherits(conn, "error")) {
    return(failure(paste("Database connection failed:", conditionMessage(conn))))
  }
  on.exit(DBI::dbDisconnect(conn), add = TRUE)

  tryCatch({
    state <- pubtator_read_cache_state(conn, q_hash)

    report_progress("fetch", "Fetching publications from PubTator...", current = 0, total = max_pages)
    fetched <- if (replace) {
      walk <- pubtator_walk_pages(query, 1L, max_pages, progress_fn = progress_fn)
      walk$complete_pages <- walk$last_page
      walk
    } else {
      pubtator_collect_incremental(
        query, max_pages, state$cached_pages, state$known_keys, progress_fn = progress_fn
      )
    }

    if (!is.null(fetched$failed_page) && (replace || fetched$complete_pages == 0)) {
      return(failure(sprintf(
        "PubTator page %d could not be fetched (%s); the cache was not changed",
        fetched$failed_page, fetched$error
      ), if (!is.na(state$query_id)) state$query_id))
    }
    if (nrow(fetched$data) == 0 && (replace || is.na(state$query_id))) {
      return(failure("No results found from PubTator API; the cache was not changed"))
    }

    pmids <- unique(c(fetched$data$pmid, if (!replace) state$unannotated_pmids))
    pmids <- pmids[!is.na(pmids)]
    report_progress("annotations", sprintf("Fetching annotations for %d publications...", length(pmids)),
                    current = max_pages, total = max_pages + 1)
    docs <- pubtator_v3_data_from_pmids(pmids)
    failed_pmids <- attr(docs, "failed_pmids")
    if (replace && length(failed_pmids) > 0) {
      return(failure(sprintf(
        "Annotations for %d publications could not be fetched; the cache was not changed",
        length(failed_pmids)
      ), if (!is.na(state$query_id)) state$query_id))
    }

    report_progress("store", "Writing publications and gene symbols...",
                    current = max_pages, total = max_pages + 1)
    query_id <- pubtator_store_update(
      conn, query, q_hash,
      publications = fetched$data,
      annotations = pubtator_annotation_rows(docs),
      complete_pages = as.integer(fetched$complete_pages),
      total_pages = as.integer(fetched$total_pages),
      replace = replace
    )

    pub_count <- db_execute_query(
      "SELECT COUNT(*) AS cnt FROM pubtator_search_cache WHERE query_id = ?",
      list(query_id), conn = conn
    )$cnt[[1]]

    problems <- c(
      if (!is.null(fetched$failed_page)) {
        sprintf("page %d could not be fetched (%s); the next update resumes there",
                fetched$failed_page, fetched$error)
      },
      if (length(failed_pmids) > 0) {
        sprintf("annotations for %d publications could not be fetched; the next update retries them",
                length(failed_pmids))
      }
    )
    message <- sprintf(
      "Added %d publications (%d cached, %d pages complete)",
      nrow(fetched$data), as.integer(pub_count), as.integer(fetched$complete_pages)
    )
    if (length(problems) > 0) {
      message <- paste0(message, "; ", paste(problems, collapse = "; "))
    }
    log_info(skip_formatter(paste("PubTator update:", message)))

    list(
      success = length(problems) == 0,
      query_id = query_id,
      pages_cached = as.integer(fetched$complete_pages),
      pages_total = as.integer(fetched$total_pages),
      publications_count = pub_count,
      publications_added = nrow(fetched$data),
      message = message
    )
  }, error = function(e) {
    failure(paste("Error:", conditionMessage(e)))
  })
}
