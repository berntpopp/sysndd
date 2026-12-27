# functions/pubtator-client.R
#### PubTator BioCJSON API client: rate limiting, URL construction, data fetching
#### Every function here raises on an upstream failure unless documented otherwise.

require(jsonlite)
require(logger)
log_threshold(INFO)

#------------------------------------------------------------------------------
# PubTator API Rate Limiting Configuration
# NCBI E-utilities rate limit: 3 req/s without API key, 10 req/s with key.
# Reference: https://www.ncbi.nlm.nih.gov/books/NBK25497/#chapter2.Usage_Guidelines_and_Requiremen
#------------------------------------------------------------------------------
PUBTATOR_RATE_LIMIT_DELAY <- 0.35 # seconds between requests (~2.86 req/s, under NCBI 3 req/s limit)
PUBTATOR_MAX_PMIDS_PER_REQUEST <- 100 # batch size for PMID fetches
PUBTATOR_MAX_RETRIES <- 3
PUBTATOR_BACKOFF_BASE <- 2 # exponential backoff base (seconds)

#------------------------------------------------------------------------------
# HTTP layer
#------------------------------------------------------------------------------
#' Read a PubTator URL as text, raising on every failure
#'
#' The timeout is `getOption("timeout")`: the public request path lowers it to
#' its `external_proxy_budget()`, batch callers keep the R default.
#'
#' @param url Full URL (`file://` works too, for tests).
#' @return The response body as one string.
#'   Raises `pubtator_http_error` (with a `status` field) for an HTTP status of
#'   400 or above, and a plain error for transport failures or an empty body.
pubtator_get_text <- function(url) {
  handle <- curl::new_handle(
    timeout = as.integer(max(1, getOption("timeout", 60))),
    useragent = "SysNDD/1.0 (https://sysndd.dbmr.unibe.ch)"
  )
  response <- curl::curl_fetch_memory(url, handle = handle)
  if (response$status_code >= 400) {
    rlang::abort(
      paste("PubTator returned HTTP", response$status_code),
      class = "pubtator_http_error",
      status = as.integer(response$status_code)
    )
  }
  body <- rawToChar(response$content)
  Encoding(body) <- "UTF-8"
  if (!nzchar(trimws(body))) {
    stop("PubTator returned an empty response", call. = FALSE)
  }
  body
}

pubtator_search_url <- function(query, page, sort = NULL,
                                api_base_url = "https://www.ncbi.nlm.nih.gov/research/pubtator3-api/") {
  url <- paste0(api_base_url, "search/?text=", URLencode(query, reserved = TRUE), "&page=", page)
  if (!is.null(sort)) {
    url <- paste0(url, "&sort=", URLencode(sort, reserved = TRUE))
  }
  url
}

#------------------------------------------------------------------------------
# Retrieve Total Number of Pages from PubTator API v3
#------------------------------------------------------------------------------
#' Retrieve Total Number of Pages from PubTator API v3 for a Given Query
#'
#' @param query Character string containing the search query for PubTator.
#'
#' @return Total number of pages available for the query (0 = no results), or
#'   NULL (with a warning) if the request fails.
#' @export
pubtator_v3_total_pages_from_query <- function(query) {
  tryCatch(
    {
      response_search <- fromJSON(pubtator_get_text(pubtator_search_url(query, 1)), flatten = TRUE)
      total_pages <- response_search$total_pages
      if (length(total_pages) != 1 || is.na(total_pages)) {
        stop("response carries no total_pages", call. = FALSE)
      }
      log_info("Successfully retrieved total_pages = {total_pages} for query: {query}")
      total_pages
    },
    error = function(e) {
      warning_msg <- paste(
        "Failed to fetch the total pages for the query:",
        query, "Error:", conditionMessage(e)
      )
      log_warn(skip_formatter(warning_msg))
      warning(warning_msg)
      NULL
    }
  )
}

#------------------------------------------------------------------------------
# Fetch search result pages
#------------------------------------------------------------------------------
PUBTATOR_SEARCH_COLUMNS <- c("id", "pmid", "doi", "title", "journal", "date", "score", "text_hl")

#' Fetch one page of PubTator search results
#'
#' An unusable answer (transport error, HTTP error, missing `total_pages`, or an
#' empty page inside the advertised range) raises, so that a caller can never
#' mistake an outage for "no more publications".
#'
#' @param query PubTator query string.
#' @param page Page number.
#' @param sort Sort parameter; newest publications come first by default.
#' @return `list(data = <tibble with PUBTATOR_SEARCH_COLUMNS>, total_pages = <int>)`.
pubtator_fetch_search_page <- function(query, page, sort = "date desc") {
  response <- jsonlite::fromJSON(pubtator_get_text(pubtator_search_url(query, page, sort)), flatten = TRUE)
  total_pages <- response$total_pages
  if (length(total_pages) != 1 || is.na(total_pages)) {
    stop("PubTator search response carries no total_pages", call. = FALSE)
  }
  results <- response$results
  if (is.data.frame(results) && !"id" %in% names(results)) {
    results$id <- results[["_id"]]
  }
  if (!is.data.frame(results) || nrow(results) == 0) {
    if (page <= total_pages) {
      stop(sprintf("PubTator returned an empty page %d of %d", page, total_pages), call. = FALSE)
    }
    results <- data.frame()
  }

  data <- dplyr::select(tibble::as_tibble(results), dplyr::any_of(PUBTATOR_SEARCH_COLUMNS))
  for (missing_col in setdiff(PUBTATOR_SEARCH_COLUMNS, names(data))) {
    data[[missing_col]] <- rep(NA, nrow(data))
  }
  data <- dplyr::mutate(
    data,
    dplyr::across(c("id", "doi", "title", "journal", "date", "text_hl"), as.character),
    pmid = suppressWarnings(as.integer(pmid)),
    score = as.numeric(score)
  )
  list(data = data[PUBTATOR_SEARCH_COLUMNS], total_pages = as.integer(total_pages))
}

#' Call `fn` with PubTator pacing, retrying with exponential backoff
#'
#' @param fn Zero-argument function that raises on failure.
#' @param max_retries Retries after the first attempt.
#' @param label Used in log messages.
#' @return The value of `fn()`; re-raises the last error once retries are used up.
pubtator_call_with_retry <- function(fn, max_retries = PUBTATOR_MAX_RETRIES, label = "request") {
  attempt <- 0
  repeat {
    result <- tryCatch(list(value = fn()), error = function(e) e)
    if (!inherits(result, "error")) {
      return(result$value)
    }
    attempt <- attempt + 1
    log_warn(skip_formatter(sprintf(
      "PubTator %s failed (attempt %d of %d): %s",
      label, attempt, max_retries + 1, conditionMessage(result)
    )))
    if (attempt > max_retries) {
      stop(result)
    }
    Sys.sleep(PUBTATOR_BACKOFF_BASE^attempt + runif(1, 0, 1))
  }
}

#' Documents of one annotation batch, reduced to the columns the parser reads.
#' The remaining columns change type between batches and could not be combined.
#' @noRd
pubtator_batch_documents <- function(url) {
  docs <- pubtator_parse_biocjson(url)
  if (is.null(docs)) {
    return(NULL)
  }
  if (!all(c("id", "passages") %in% names(docs)) || !is.list(docs$passages)) {
    stop("PubTator documents lack 'id' or 'passages'", call. = FALSE)
  }
  tibble::tibble(id = as.character(docs$id), passages = docs$passages)
}

#------------------------------------------------------------------------------
# Fetch & Process Annotations Data from PubTator API v3 Based on PMIDs
#------------------------------------------------------------------------------
#' Fetch & Process Annotations Data from PubTator API v3 Based on PMIDs
#'
#' Given a list of PMIDs, fetch annotations via BioCJSON API. A batch that keeps
#' failing does not abort the others: its PMIDs are reported in the
#' `failed_pmids` attribute, and callers must not treat those publications as
#' annotated.
#'
#' @param pmids Vector of PubMed IDs
#' @param max_pmids_per_request numeric
#' @param max_retries numeric
#' @param api_base_url ...
#' @param endpoint_annotations ...
#'
#' @return Data frame of documents with a `failed_pmids` attribute, or NULL when
#'   PubTator has no documents for these PMIDs.
#' @export
pubtator_v3_data_from_pmids <- function(pmids,
                                        max_pmids_per_request = PUBTATOR_MAX_PMIDS_PER_REQUEST,
                                        max_retries = PUBTATOR_MAX_RETRIES,
                                        api_base_url = "https://www.ncbi.nlm.nih.gov/research/pubtator3-api/",
                                        endpoint_annotations = "publications/export/biocjson") {
  if (is.null(pmids) || length(pmids) == 0) {
    log_info("No PMIDs supplied; returning NULL.")
    return(NULL)
  }

  batches <- split(pmids, ceiling(seq_along(pmids) / max_pmids_per_request))
  docs <- vector("list", length(batches))
  failed_pmids <- pmids[0]

  for (i in seq_along(batches)) {
    if (i > 1) Sys.sleep(PUBTATOR_RATE_LIMIT_DELAY)
    url <- paste0(api_base_url, endpoint_annotations, "?pmids=", paste(batches[[i]], collapse = ","))
    docs[[i]] <- tryCatch(
      pubtator_call_with_retry(
        function() pubtator_batch_documents(URLencode(url)),
        max_retries = max_retries,
        label = sprintf("annotation batch %d/%d", i, length(batches))
      ),
      error = function(e) {
        failed_pmids <<- c(failed_pmids, batches[[i]])
        NULL
      }
    )
  }

  docs_df <- dplyr::bind_rows(docs)
  log_info("Fetched annotations: {nrow(docs_df)} documents, {length(failed_pmids)} PMIDs failed.")
  if (nrow(docs_df) == 0 && length(failed_pmids) == 0) {
    return(NULL)
  }
  attr(docs_df, "failed_pmids") <- failed_pmids
  docs_df
}
