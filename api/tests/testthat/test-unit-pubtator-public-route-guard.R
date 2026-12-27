# tests/testthat/test-unit-pubtator-public-route-guard.R
#
# Guard (#6): the two public pubtator GET routes made live PubTator calls with
# raw fetchers (no budget, no per-request ceiling). /pubtator/search must route
# through the budget-bounded helper, and /pubtator/cache-status (user-supplied,
# cache-defeating query) must be role-gated AND budget-bounded.
#
# Source scan — runs on host.

test_that("public pubtator routes are budget-bounded and cache-status is gated", {
  ep <- paste(readLines(file.path(get_api_dir(), "endpoints", "publication_endpoints.R"),
                        warn = FALSE), collapse = "\n")

  # Both public routes go through the budget-bounded helpers.
  expect_true(grepl("pubtator_public_search", ep, fixed = TRUE))
  expect_true(grepl("pubtator_public_total_pages", ep, fixed = TRUE))

  # The cache-status handler must require a role (operational probe, not public).
  cs_idx <- regexpr("@get /pubtator/cache-status", ep, fixed = TRUE)
  expect_gt(cs_idx, 0)
  cs_block <- substr(ep, cs_idx, cs_idx + 500)
  expect_true(grepl("require_role", cs_block),
              info = "/pubtator/cache-status must be role-gated")
})

test_that("pubtator public helpers derive their budget + enforce the request ceiling", {
  h <- paste(readLines(file.path(get_api_dir(), "functions", "publication-endpoint-helpers.R"),
                       warn = FALSE), collapse = "\n")
  expect_true(grepl('external_proxy_budget("pubtator"', h, fixed = TRUE))
  expect_true(grepl('external_proxy_with_timing("pubtator"', h, fixed = TRUE))
  # No hardcoded req_timeout / options(timeout = <literal>) — must derive from budget.
  expect_true(grepl("options(timeout = budget$max_seconds)", h, fixed = TRUE))
  # A retry loop's backoff sleeps would hold a worker past the budget.
  expect_false(grepl("pubtator_call_with_retry", h, fixed = TRUE))
})

test_that("the public search makes one request and turns a failure into a 503", {
  source_pubtator_modules()
  source_api_file("functions/external-proxy-request-state.R", local = FALSE, envir = globalenv())
  source_api_file("functions/external-proxy-circuit-breaker.R", local = FALSE, envir = globalenv())
  source_api_file("functions/external-proxy-functions.R", local = FALSE, envir = globalenv())
  source_api_file("functions/publication-endpoint-helpers.R", local = FALSE, envir = globalenv())
  fake <- local_fake_pubtator(120:101)
  external_proxy_request_reset()

  ok <- pubtator_public_search("brca1", 2)
  expect_equal(ok$pmids$pmid, 110:101)
  expect_equal(ok$total_pages, 2L)
  expect_length(fake$requests, 1)

  # Behind the last page: an empty result, not an outage.
  beyond <- pubtator_public_search("brca1", 9)
  expect_false(isTRUE(beyond$error))
  expect_equal(nrow(beyond$pmids), 0)

  fake$fail_pages <- 1L
  failed <- pubtator_public_search("brca1", 1)
  expect_true(failed$error)
  expect_equal(failed$status, 503L)
})
