# functions/pubtator-page-walk.R
#### Which PubTator search pages to request, and how far the cache is complete
####
#### Search results are sorted newest first, so new publications push older ones
#### to later pages. The cache therefore records a watermark ("the first N pages
#### are complete") and every incremental run starts again at page 1.
#### No database access here: callers fetch first and open a transaction later.

require(logger)

# Publications indexed late can sit below a page that holds nothing new, so one
# fully known page is not proof that the walk has caught up.
PUBTATOR_KNOWN_PAGES_TO_STOP <- 3L

#' Identity of a search result row (PMID, or the PubTator id if it has none)
#' @return Character vector; NA for a row without any identifier.
pubtator_result_key <- function(pmid, id) {
  ifelse(
    !is.na(pmid), paste0("pmid:", pmid),
    ifelse(!is.na(id) & nzchar(id), paste0("id:", id), NA_character_)
  )
}

#' Fetch consecutive search pages
#'
#' Stops at `end_page`, at the last available page, at the first page that still
#' fails after its retries, or (with `known_keys`) after
#' `PUBTATOR_KNOWN_PAGES_TO_STOP` pages in a row that hold only known results.
#'
#' @param query PubTator query string.
#' @param start_page,end_page Page range (inclusive).
#' @param known_keys Keys of cached results (see `pubtator_result_key()`), or
#'   NULL to fetch the whole range.
#' @param max_retries Retries per page.
#' @param progress_fn Optional progress reporter.
#' @param fetch_page_fn Page fetcher (injectable for tests).
#' @return List with `data` (deduplicated rows), `last_page` (last page fetched,
#'   `start_page - 1` if none), `last_page_has_known`, `caught_up`,
#'   `total_pages`, and `failed_page` / `error` (NULL unless a page failed).
pubtator_walk_pages <- function(query, start_page, end_page,
                                known_keys = NULL,
                                max_retries = PUBTATOR_MAX_RETRIES,
                                progress_fn = NULL,
                                fetch_page_fn = pubtator_fetch_search_page) {
  pages <- list()
  walk <- list(
    last_page = start_page - 1L, last_page_has_known = FALSE,
    caught_up = FALSE, total_pages = NA_integer_
  )
  known_run <- 0L
  page <- start_page

  while (page <= end_page) {
    if (page > start_page) Sys.sleep(PUBTATOR_RATE_LIMIT_DELAY)
    current <- page
    result <- tryCatch(
      pubtator_call_with_retry(
        function() fetch_page_fn(query, current),
        max_retries = max_retries, label = sprintf("search page %d", current)
      ),
      error = function(e) e
    )
    if (inherits(result, "error")) {
      walk$failed_page <- page
      walk$error <- conditionMessage(result)
      break
    }

    pages[[length(pages) + 1L]] <- result$data
    walk$last_page <- page
    walk$total_pages <- result$total_pages
    if (!is.null(progress_fn)) {
      tryCatch(
        progress_fn("fetch", sprintf("Fetched page %d of up to %d", page, end_page),
                    current = page, total = end_page),
        error = function(e) NULL
      )
    }

    if (!is.null(known_keys)) {
      is_known <- pubtator_result_key(result$data$pmid, result$data$id) %in% known_keys
      walk$last_page_has_known <- any(is_known)
      known_run <- if (all(is_known)) known_run + 1L else 0L
      if (known_run >= PUBTATOR_KNOWN_PAGES_TO_STOP) {
        walk$caught_up <- TRUE
        break
      }
    }
    if (page >= result$total_pages) {
      break
    }
    page <- page + 1L
  }

  data <- if (length(pages) > 0) dplyr::bind_rows(pages) else tibble::tibble(pmid = integer(), id = character())
  # A publication can move to the next page while the walk is running.
  keys <- pubtator_result_key(data$pmid, data$id)
  walk$data <- data[!is.na(keys) & !duplicated(keys), , drop = FALSE]
  walk
}

#' Collect the publications missing from the cache and the new watermark
#'
#' First walks from page 1 until it meets the cached publications, then
#' continues below the watermark if the cache is not yet `max_pages` deep.
#'
#' The returned `complete_pages` counts only pages without a gap in front of
#' them. After a failed page it ends just before that page, so the next run
#' resumes there; it never moves past a page that was not fetched.
#'
#' @param query PubTator query string.
#' @param max_pages Depth to fill.
#' @param cached_pages Current watermark (0 for a new query).
#' @param known_keys Keys of the cached results.
#' @param page_size Results per page.
#' @param progress_fn Optional progress reporter.
#' @param walk_fn Page walker (injectable for tests).
#' @return List with `data` (new rows only), `complete_pages`, `total_pages`,
#'   and `failed_page` / `error` (NULL unless a page failed).
pubtator_collect_incremental <- function(query, max_pages, cached_pages, known_keys,
                                         page_size = 10L, progress_fn = NULL,
                                         walk_fn = pubtator_walk_pages) {
  is_new <- function(data) {
    !(pubtator_result_key(data$pmid, data$id) %in% known_keys)
  }

  front <- walk_fn(query, 1L, max_pages, known_keys = known_keys, progress_fn = progress_fn)
  rows <- front$data[is_new(front$data), , drop = FALSE]
  result <- list(
    data = rows, complete_pages = front$last_page, total_pages = front$total_pages,
    failed_page = front$failed_page, error = front$error
  )
  if (!is.null(front$failed_page)) {
    return(result)
  }

  if (front$caught_up || front$last_page_has_known) {
    # The cached pages follow directly, moved down by the publications just found.
    result$complete_pages <- max(front$last_page, cached_pages + nrow(rows) %/% page_size)
  }
  if (!is.na(result$total_pages)) {
    result$complete_pages <- min(result$complete_pages, result$total_pages)
    max_pages <- min(max_pages, result$total_pages)
  }

  if (result$complete_pages < max_pages) {
    rest <- walk_fn(query, result$complete_pages + 1L, max_pages, progress_fn = progress_fn)
    rows <- dplyr::bind_rows(rows, rest$data[is_new(rest$data), , drop = FALSE])
    rows <- rows[!duplicated(pubtator_result_key(rows$pmid, rows$id)), , drop = FALSE]
    result$data <- rows
    result$complete_pages <- rest$last_page
    result$failed_page <- rest$failed_page
    result$error <- rest$error
  }
  result
}
