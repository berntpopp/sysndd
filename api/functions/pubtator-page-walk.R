# functions/pubtator-page-walk.R
#### Which PubTator search pages to request, and how far the cache is complete
####
#### Search results are sorted by publication date, not by when PubTator indexed
#### them. A paper indexed weeks late therefore appears deep in the list, below
#### any number of pages that hold only known papers, so no page may be skipped
#### because the pages above it are known. Every run walks its whole range.
#### No database access here: callers fetch first and open a transaction later.

require(logger)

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
#' Stops at `end_page`, at the last available page, or at the first page that
#' still fails after its retries.
#'
#' @param query PubTator query string.
#' @param start_page,end_page Page range (inclusive).
#' @param max_retries Retries per page.
#' @param progress_fn Optional progress reporter.
#' @param fetch_page_fn Page fetcher (injectable for tests).
#' @return List with `data` (deduplicated rows), `last_page` (last page fetched,
#'   `start_page - 1` if none), `total_pages`, and `failed_page` / `error` (NULL
#'   unless a page failed).
pubtator_walk_pages <- function(query, start_page, end_page,
                                max_retries = PUBTATOR_MAX_RETRIES,
                                progress_fn = NULL,
                                fetch_page_fn = pubtator_fetch_search_page) {
  pages <- list()
  walk <- list(last_page = start_page - 1L, total_pages = NA_integer_)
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
#' Walks pages 1 to `max_pages` and returns what the cache does not hold yet.
#'
#' The returned `complete_pages` counts only pages without a gap in front of
#' them. After a failed page it ends just before that page, so the gap stays
#' visible and the next run closes it. A successful run that looks at fewer
#' pages than an earlier one keeps the higher count.
#'
#' @param query PubTator query string.
#' @param max_pages Depth to fill.
#' @param cached_pages Current watermark (0 for a new query).
#' @param known_keys Keys of the cached results.
#' @param progress_fn Optional progress reporter.
#' @param walk_fn Page walker (injectable for tests).
#' @return List with `data` (new rows only), `complete_pages`, `total_pages`,
#'   and `failed_page` / `error` (NULL unless a page failed).
pubtator_collect_incremental <- function(query, max_pages, cached_pages, known_keys,
                                         progress_fn = NULL,
                                         walk_fn = pubtator_walk_pages) {
  walk <- walk_fn(query, 1L, max_pages, progress_fn = progress_fn)
  is_new <- !(pubtator_result_key(walk$data$pmid, walk$data$id) %in% known_keys)
  complete_pages <- walk$last_page
  if (is.null(walk$failed_page)) {
    complete_pages <- min(max(walk$last_page, cached_pages), walk$total_pages)
  }
  list(
    data = walk$data[is_new, , drop = FALSE],
    complete_pages = as.integer(complete_pages), total_pages = walk$total_pages,
    failed_page = walk$failed_page, error = walk$error
  )
}
