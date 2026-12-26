# test-unit-pubtator-functions.R
#
# Which PubTator pages an update requests and how far it reports the cache as
# complete, against an in-memory PubTator (helper-pubtator-fake.R). The database
# side is covered by test-integration-pubtator-cache-update.R.

library(testthat)

source_pubtator_modules()

requested_pages <- function(fake) {
  urls <- grep("/search/", fake$requests, value = TRUE)
  as.integer(sub(".*[?&]page=([0-9]+).*", "\\1", urls))
}
keys <- function(pmids) paste0("pmid:", pmids)

test_that("the request pace stays under NCBI's limit of 3 per second", {
  expect_lt(1 / PUBTATOR_RATE_LIMIT_DELAY, 3)
})

test_that("a first run walks from page 1 and stops at the last page", {
  fake <- local_fake_pubtator(125:101)
  result <- pubtator_collect_incremental("q", max_pages = 50, cached_pages = 0L, known_keys = character())
  expect_equal(result$data$pmid, 125:101)
  expect_equal(result$complete_pages, 3L)
  expect_equal(result$total_pages, 3L)
  expect_equal(requested_pages(fake), 1:3)
})

test_that("papers indexed late are found below any number of known pages", {
  pmids <- 1000:501
  fake <- local_fake_pubtator(pmids)
  # Everything is cached except one publication on page 2 and one on page 41.
  missing <- pmids[c(15, 405)]
  result <- pubtator_collect_incremental(
    "q", max_pages = 50, cached_pages = 50L, known_keys = keys(setdiff(pmids, missing))
  )
  expect_setequal(result$data$pmid, missing)
  expect_equal(requested_pages(fake), 1:50)
  expect_equal(result$complete_pages, 50L)
})

test_that("a run over fewer pages than before keeps the higher page count", {
  local_fake_pubtator(1000:501)
  result <- pubtator_collect_incremental("q", max_pages = 5, cached_pages = 20L, known_keys = keys(1000:801))
  expect_equal(result$complete_pages, 20L)
  # ... but not more pages than the result still has.
  local_fake_pubtator(1000:981)
  expect_equal(pubtator_collect_incremental("q", 5, 20L, character())$complete_pages, 2L)
})

test_that("a page that fails below the cached ones ends the page count in front of it", {
  fake <- local_fake_pubtator(1000:801)
  fake$fail_pages <- 8L
  result <- pubtator_collect_incremental("q", max_pages = 20, cached_pages = 5L, known_keys = keys(1000:951))
  expect_equal(result$failed_page, 8L)
  expect_equal(result$complete_pages, 7L)
  expect_equal(result$data$pmid, 950:931)

  fake$fail_pages <- integer()
  resumed <- pubtator_collect_incremental("q", max_pages = 20, cached_pages = 7L, known_keys = keys(1000:931))
  expect_equal(resumed$data$pmid, 930:801)
  expect_equal(resumed$complete_pages, 20L)
})

test_that("a failed page ends the walk in front of it", {
  fake <- local_fake_pubtator(200:101)
  fake$fail_pages <- 4L
  walk <- pubtator_walk_pages("q", 1L, 10L)
  expect_equal(walk$last_page, 3L)
  expect_equal(walk$failed_page, 4L)
  expect_match(walk$error, "502")
  expect_equal(walk$data$pmid, 200:171)
})

test_that("an empty page inside the reported range is a failure, not the end", {
  local_global_bindings(pubtator_get_text = function(url) '{"results": [], "count": 90, "total_pages": 9}')
  expect_error(pubtator_fetch_search_page("q", 2), "empty page 2 of 9")
  # Behind the last page an empty answer is correct.
  expect_equal(nrow(pubtator_fetch_search_page("q", 10)$data), 0)
})

test_that("a query without results is valid", {
  local_fake_pubtator(integer())
  page <- pubtator_fetch_search_page("q", 1)
  expect_equal(nrow(page$data), 0)
  expect_equal(page$total_pages, 0L)
})

test_that("a search response without total_pages is a failure", {
  local_global_bindings(pubtator_get_text = function(url) '{"detail": "busy"}')
  expect_error(pubtator_fetch_search_page("q", 1), "total_pages")
})

test_that("failed annotation batches are reported with their PMIDs", {
  fake <- local_fake_pubtator(integer())
  fake$on_request <- function(url) if (grepl("pmids=3", url)) stop("HTTP 500", call. = FALSE)
  docs <- pubtator_v3_data_from_pmids(1:4, max_pmids_per_request = 2)
  expect_equal(docs$id, c("1", "2"))
  expect_equal(attr(docs, "failed_pmids"), 3:4)
  expect_null(pubtator_v3_data_from_pmids(NULL))
})

test_that("annotation rows always have every target column", {
  docs <- tibble::tibble(id = "5", passages = list(data.frame(text = "t")))
  docs$passages[[1]]$annotations <- list(data.frame(id = "1", text = "x"))
  docs$passages[[1]]$annotations[[1]]$infons <- data.frame(type = "Chemical", identifier = "C1")
  rows <- pubtator_annotation_rows(docs)
  expect_equal(names(rows), PUBTATOR_ANNOTATION_COLUMNS)
  expect_equal(rows$type, "Chemical")
  expect_equal(rows$pmid, 5L)
})
