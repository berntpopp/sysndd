# test-integration-pubtator-cache-update.R
#
# pubtator_db_update_async() against real MySQL and an in-memory PubTator.
#
# Not wrapped in with_test_db_transaction(): the function opens its own
# connection and transaction, and that transaction is part of what is tested.
# Every block uses its own query text and removes its rows afterwards.

library(testthat)

source_pubtator_modules()

local_pubtator_db <- function(query, .frame = parent.frame()) {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(conn), envir = .frame)
  if (!DBI::dbExistsTable(conn, "pubtator_query_cache")) skip("PubTator tables not present")
  withr::defer({
    DBI::dbExecute(conn, "DELETE a FROM pubtator_annotation_cache a
      JOIN pubtator_search_cache s ON s.search_id = a.search_id
      JOIN pubtator_query_cache q ON q.query_id = s.query_id WHERE q.query_text = ?",
      params = list(query))
    DBI::dbExecute(conn, "DELETE s FROM pubtator_search_cache s
      JOIN pubtator_query_cache q ON q.query_id = s.query_id WHERE q.query_text = ?",
      params = list(query))
    DBI::dbExecute(conn, "DELETE FROM pubtator_query_cache WHERE query_text = ?", params = list(query))
  }, envir = .frame, priority = "first")
  local_global_bindings(async_job_db_connect = function(...) get_test_db_connection(), .frame = .frame)
  conn
}

cached_pmids <- function(conn, query) {
  DBI::dbGetQuery(conn, "SELECT s.pmid FROM pubtator_search_cache s
    JOIN pubtator_query_cache q ON q.query_id = s.query_id
    WHERE q.query_text = ? ORDER BY s.pmid DESC", params = list(query))$pmid
}
cached_pages <- function(conn, query) {
  DBI::dbGetQuery(conn, "SELECT queried_page_number AS n FROM pubtator_query_cache WHERE query_text = ?",
                  params = list(query))$n
}
annotation_count <- function(conn, query) {
  as.integer(DBI::dbGetQuery(conn, "SELECT COUNT(*) AS n FROM pubtator_annotation_cache a
    JOIN pubtator_search_cache s ON s.search_id = a.search_id
    JOIN pubtator_query_cache q ON q.query_id = s.query_id WHERE q.query_text = ?",
    params = list(query))$n)
}

test_that("a repeated update adds publications that appeared on page 1", {
  query <- "it pubtator new on page one"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(2000:1951)

  first <- pubtator_db_update_async(query, max_pages = 5)
  expect_true(first$success, info = first$message)
  expect_equal(cached_pmids(conn, query), 2000:1951)

  fake$pmids <- 2003:1951
  second <- pubtator_db_update_async(query, max_pages = 5)
  expect_true(second$success, info = second$message)
  expect_equal(second$publications_added, 3L)
  expect_equal(cached_pmids(conn, query), 2003:1951)
  # Each publication keeps one gene and one species annotation.
  expect_equal(annotation_count(conn, query), 106L)
})

test_that("an update continues below the pages that are already complete", {
  query <- "it pubtator continue"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(3000:2901)

  pubtator_db_update_async(query, max_pages = 4)
  expect_equal(cached_pages(conn, query), 4L)

  fake$pmids <- 3002:2901
  result <- pubtator_db_update_async(query, max_pages = 20)
  expect_true(result$success, info = result$message)
  expect_equal(cached_pmids(conn, query), 3002:2901)
  expect_equal(cached_pages(conn, query), 11L)
})

test_that("a failed page is not recorded as complete and is fetched next time", {
  query <- "it pubtator failed page"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(4000:3951)
  fake$fail_pages <- 3L

  partial <- pubtator_db_update_async(query, max_pages = 5)
  expect_false(partial$success)
  expect_match(partial$message, "page 3")
  expect_equal(cached_pages(conn, query), 2L)
  expect_equal(cached_pmids(conn, query), 4000:3981)

  fake$fail_pages <- integer()
  resumed <- pubtator_db_update_async(query, max_pages = 5)
  expect_true(resumed$success, info = resumed$message)
  expect_equal(cached_pmids(conn, query), 4000:3951)
})

test_that("a page that fails while the cache is deepened is not counted", {
  query <- "it pubtator failed deeper page"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(4500:4401)
  expect_true(pubtator_db_update_async(query, max_pages = 3)$success)

  fake$fail_pages <- 6L
  partial <- pubtator_db_update_async(query, max_pages = 10)
  expect_false(partial$success)
  expect_equal(partial$pages_cached, 5L)
  expect_equal(cached_pages(conn, query), 5L)
  expect_equal(cached_pmids(conn, query), 4500:4451)

  # The next run also finds a paper that was indexed late, on a cached page.
  fake$fail_pages <- integer()
  fake$pmids <- c(4500:4481, 4000L, 4480:4401)
  expect_true(pubtator_db_update_async(query, max_pages = 10)$success)
  expect_equal(cached_pages(conn, query), 10L)
  expect_true(all(c(4000L, 4450:4402) %in% cached_pmids(conn, query)))
})

test_that("a full update that fails leaves the cache as it was", {
  query <- "it pubtator failed replace"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(5000:4971)
  pubtator_db_update_async(query, max_pages = 3)
  before <- cached_pmids(conn, query)
  annotations_before <- annotation_count(conn, query)

  fake$fail_pages <- 1L
  expect_false(pubtator_db_update_async(query, max_pages = 3, do_full_update = TRUE)$success)
  fake$fail_pages <- 2L
  expect_false(pubtator_db_update_async(query, max_pages = 3, do_full_update = TRUE)$success)
  fake$fail_pages <- integer()
  fake$fail_annotations <- TRUE
  expect_false(pubtator_db_update_async(query, max_pages = 3, do_full_update = TRUE)$success)
  fake$fail_annotations <- FALSE
  fake$pmids <- integer()
  expect_false(pubtator_db_update_async(query, max_pages = 3, do_full_update = TRUE)$success)

  expect_equal(cached_pmids(conn, query), before)
  expect_equal(annotation_count(conn, query), annotations_before)
})

test_that("a full update replaces the publications and leaves no orphaned annotations", {
  query <- "it pubtator replace"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(6000:5971)
  pubtator_db_update_async(query, max_pages = 3)
  orphans <- "SELECT COUNT(*) AS n FROM pubtator_annotation_cache a
              LEFT JOIN pubtator_search_cache s ON s.search_id = a.search_id WHERE s.search_id IS NULL"
  orphans_before <- as.integer(DBI::dbGetQuery(conn, orphans)$n)

  fake$pmids <- 6100:6091
  result <- pubtator_db_update_async(query, max_pages = 3, do_full_update = TRUE)
  expect_true(result$success, info = result$message)
  expect_equal(cached_pmids(conn, query), 6100:6091)
  expect_equal(as.integer(DBI::dbGetQuery(conn, orphans)$n), orphans_before)
})

test_that("missing annotations are retried by the next update", {
  query <- "it pubtator annotation retry"
  conn <- local_pubtator_db(query)
  fake <- local_fake_pubtator(7000:6991)
  fake$fail_annotations <- TRUE
  first <- pubtator_db_update_async(query, max_pages = 1)
  expect_false(first$success)
  expect_equal(length(cached_pmids(conn, query)), 10L)
  expect_equal(annotation_count(conn, query), 0L)

  fake$fail_annotations <- FALSE
  expect_true(pubtator_db_update_async(query, max_pages = 1)$success)
  expect_equal(annotation_count(conn, query), 20L)
})

test_that("a publication cached for another query still gets its own annotations", {
  conn <- local_pubtator_db("it pubtator shared a")
  conn_b <- local_pubtator_db("it pubtator shared b")
  local_fake_pubtator(7100:7091)
  pubtator_db_update_async("it pubtator shared a", max_pages = 1)
  pubtator_db_update_async("it pubtator shared b", max_pages = 1)
  expect_equal(annotation_count(conn_b, "it pubtator shared b"), 20L)
})

test_that("PubTator is never called while a transaction is open", {
  query <- "it pubtator no http in transaction"
  local_pubtator_db(query)
  fake <- local_fake_pubtator(8000:7981)
  open_transactions <- 0L
  real_transaction <- DBI::dbWithTransaction
  local_mocked_bindings(
    dbWithTransaction = function(conn, code, ...) {
      open_transactions <<- open_transactions + 1L
      on.exit(open_transactions <<- open_transactions - 1L)
      real_transaction(conn, code, ...)
    },
    .package = "DBI"
  )
  during <- integer()
  fake$on_request <- function(url) during <<- c(during, open_transactions)
  expect_true(pubtator_db_update_async(query, max_pages = 2)$success)
  expect_gt(length(during), 2)
  expect_true(all(during == 0L))
})

test_that("gene symbols and observed counts match by Entrez id and by name", {
  query <- "it pubtator genes"
  conn <- local_pubtator_db(query)
  withr::defer(
    DBI::dbExecute(conn, "DELETE FROM non_alt_loci_set WHERE hgnc_id IN ('HGNC:99901', 'HGNC:99902')"),
    priority = "first"
  )
  DBI::dbExecute(conn, "INSERT INTO non_alt_loci_set (hgnc_id, symbol, entrez_id) VALUES
    ('HGNC:99901', 'ITGENEA', '99999901'), ('HGNC:99902', 'ITGENEB', '99999902')")
  fake <- local_fake_pubtator(9002:9000)
  fake$genes <- list(
    "9002" = list(entrez = "99999901", name = "gene a"),
    "9001" = list(entrez = "0", name = "itgeneb"),
    "9000" = list(entrez = "0", name = "something else")
  )
  expect_true(pubtator_db_update_async(query, max_pages = 1)$success)

  symbols <- DBI::dbGetQuery(conn, "SELECT s.pmid, s.gene_symbols FROM pubtator_search_cache s
    JOIN pubtator_query_cache q ON q.query_id = s.query_id WHERE q.query_text = ?
    ORDER BY s.pmid DESC", params = list(query))$gene_symbols
  expect_equal(symbols, c("ITGENEA", "ITGENEB", NA))

  observed <- pubtator_read_observed_counts(conn)
  expect_equal(observed$observed[observed$hgnc_id == "HGNC:99901"], 1L)
  expect_false("HGNC:99902" %in% observed$hgnc_id)
})
