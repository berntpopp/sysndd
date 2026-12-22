# test-unit-external-gnomad-results.R
#
# What the gnomAD and ClinVar fetchers report when an upstream answers with an
# error inside an HTTP 200, or answers only part of the request. Such an answer
# must stay distinguishable from "no data", because "no data" is cached.

library(testthat)

for (file in c("external-proxy-request-state", "external-proxy-functions", "external-proxy-clinvar-traits",
               "external-proxy-gnomad")) {
  source_api_file(paste0("functions/", file, ".R"), local = FALSE, envir = globalenv())
}

json_response <- function(body, status = 200L) {
  httr2::response(status_code = status, headers = list(`Content-Type` = "application/json"),
                  body = charToRaw(body))
}
local_gnomad_answer <- function(body, .env = parent.frame()) {
  local_mocked_bindings(req_perform = function(req, ...) json_response(body), .package = "httr2", .env = .env)
}

test_that("a GraphQL error is an error result, not 'gene not found'", {
  for (body in c('{"errors": [{"message": "Internal server error"}], "data": {"gene": null}}',
                 '{"errors": [{"message": "timeout"}]}', '{}')) {
    local_gnomad_answer(body)
    expect_true(fetch_gnomad_constraints("BRCA1")$error, info = body)
    expect_true(fetch_gnomad_clinvar_variants("BRCA1")$error, info = body)
  }
})

test_that("an unknown gene is still 'not found'", {
  local_gnomad_answer('{"errors": [{"message": "Gene not found"}], "data": {"gene": null}}')
  expect_false(fetch_gnomad_constraints("NOGENE1")$found)
  expect_false(fetch_gnomad_clinvar_variants("NOGENE1")$found)
})

test_that("an invalid symbol is a client error", {
  expect_equal(fetch_gnomad_constraints("bad;symbol")$status, 400L)
})

clinvar_variants <- function(n) lapply(seq_len(n), function(i) list(clinvar_variation_id = as.character(i)))
summary_response <- function(req) {
  ids <- strsplit(sub(".*[?&]id=([0-9,]+).*", "\\1", req$url), ",", fixed = TRUE)[[1]]
  result <- c(list(uids = as.list(ids)), stats::setNames(lapply(ids, function(id) {
    list(germline_classification = list(trait_set = list(list(trait_name = paste("trait", id)))))
  }), ids))
  json_response(as.character(jsonlite::toJSON(list(result = result), auto_unbox = TRUE)))
}

test_that("a failed ClinVar batch leaves the other batches intact and marks the result partial", {
  calls <- 0L
  local_mocked_bindings(req_perform = function(req, ...) {
    calls <<- calls + 1L
    if (calls == 2L) stop("connection reset") else summary_response(req)
  }, .package = "httr2")
  enriched <- enrich_variants_with_clinvar_traits(clinvar_variants(900))
  expect_equal(attr(enriched, "conditions_status"), "partial")
  expect_equal(enriched[[1]]$conditions, list("trait 1"))
  expect_equal(enriched[[401]]$conditions, list())
  expect_equal(enriched[[900]]$conditions, list("trait 900"))
})

test_that("ids beyond the limit are reported as truncated", {
  local_mocked_bindings(req_perform = function(req, ...) summary_response(req), .package = "httr2")
  expect_equal(attr(enrich_variants_with_clinvar_traits(clinvar_variants(1001)), "conditions_status"), "truncated")
  expect_null(attr(enrich_variants_with_clinvar_traits(clinvar_variants(3)), "conditions_status"))
})
