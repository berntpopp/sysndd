# helper-pubtator-fake.R
#
# An in-memory PubTator3 API. The PubTator functions are sourced into the global
# environment, so the fake replaces the single function that talks to the network
# (pubtator_get_text) and the waiting there, and restores both afterwards.

source_pubtator_modules <- function() {
  # Global, so that local_fake_pubtator() can replace the network call.
  for (file in c("db-helpers", "db-bulk-insert", "pubtator-client", "pubtator-page-walk",
                 "pubtator-parser", "pubtator-store", "pubtator-functions",
                 "pubtator-enrichment-metrics", "pubtator-enrichment-collector")) {
    source_api_file(file.path("functions", paste0(file, ".R")), local = FALSE, envir = globalenv())
  }
}

local_global_bindings <- function(..., .frame = parent.frame()) {
  force(.frame)
  bindings <- list(...)
  for (name in names(bindings)) {
    local({
      key <- name
      had <- exists(key, envir = globalenv(), inherits = FALSE)
      old <- if (had) get0(key, envir = globalenv(), inherits = FALSE)
      withr::defer(
        if (had) assign(key, old, envir = globalenv()) else rm(list = key, envir = globalenv()),
        envir = .frame
      )
    })
    assign(name, bindings[[name]], envir = globalenv())
  }
}

#' @param pmids PMIDs of the query result, newest first. Change `fake$pmids` to
#'   simulate newly indexed publications.
#' @return Environment: `pmids`, `fail_pages`, `fail_annotations`, `genes`
#'   (PMID -> list(entrez, name)), and `requests` (URLs seen).
local_fake_pubtator <- function(pmids, page_size = 10L, .frame = parent.frame()) {
  force(.frame)
  fake <- new.env(parent = emptyenv())
  fake$pmids <- as.integer(pmids)
  fake$fail_pages <- integer()
  fake$fail_annotations <- FALSE
  fake$genes <- list()
  fake$requests <- character()

  search_response <- function(url) {
    page <- as.integer(sub(".*[?&]page=([0-9]+).*", "\\1", url))
    if (page %in% fake$fail_pages) stop("HTTP 502 from fake PubTator", call. = FALSE)
    total <- ceiling(length(fake$pmids) / page_size)
    ids <- fake$pmids[seq_along(fake$pmids) > (page - 1) * page_size & seq_along(fake$pmids) <= page * page_size]
    jsonlite::toJSON(list(
      results = lapply(ids, function(id) {
        list(`_id` = as.character(id), pmid = id, title = paste("Title", id), journal = "J",
             date = "2026-01-02T00:00:00Z", score = 1.5, text_hl = "text")
      }),
      count = length(fake$pmids), total_pages = total
    ), auto_unbox = TRUE)
  }
  annotation_response <- function(url) {
    if (isTRUE(fake$fail_annotations)) stop("HTTP 500 from fake PubTator", call. = FALSE)
    ids <- strsplit(sub(".*pmids=", "", url), ",", fixed = TRUE)[[1]]
    docs <- lapply(ids, function(id) {
      gene <- fake$genes[[id]]
      if (is.null(gene)) gene <- list(entrez = "9999991", name = "fake gene")
      list(id = id, passages = list(list(annotations = list(
        list(id = "1", text = gene$name,
             infons = list(identifier = gene$entrez, type = "Gene", normalized_id = gene$entrez, name = gene$name)),
        list(id = "2", text = "human",
             infons = list(identifier = "9606", type = "Species", normalized_id = "9606", name = "human"))
      ))))
    })
    jsonlite::toJSON(list(PubTator3 = docs), auto_unbox = TRUE)
  }

  local_global_bindings(
    PUBTATOR_RATE_LIMIT_DELAY = 0,
    PUBTATOR_BACKOFF_BASE = 0,
    PUBTATOR_MAX_RETRIES = 0,
    pubtator_get_text = function(url) {
      fake$requests <- c(fake$requests, url)
      if (!is.null(fake$on_request)) fake$on_request(url)
      as.character(if (grepl("/search/", url)) search_response(url) else annotation_response(url))
    },
    .frame = .frame
  )
  fake
}
