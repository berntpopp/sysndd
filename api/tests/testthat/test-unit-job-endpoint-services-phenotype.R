# tests/testthat/test-unit-job-endpoint-services-phenotype.R
#
# Host-runnable unit tests for job-phenotype-submission-service.R, split out of
# test-unit-job-endpoint-services.R (which covers job-functional-submission-service.R)
# to keep both files under the 600-line ceiling (#535 S6) after the #574 Codex-review
# fixes added coverage to the functional side. Shared fixtures live in
# job-endpoint-services-fixtures.R (explicitly sourced below, mirroring the sibling
# file). See test-unit-job-endpoint-services.R's header for the full split rationale
# (maintenance-submission + query-endpoint services are covered in
# test-unit-job-endpoint-services-maintenance.R).
#
# Each service is sourced directly into an isolated environment via sys.source()
# (mirrors test-unit-job-status-result-mode.R), and every bare global name the service
# body references (pool, dw, check_duplicate_job, create_job, async_job_capacity_exceeded,
# async_job_active_count, async_job_service_store_completed, gen_mca_clust_obj_mem,
# log_warn, ...) is stubbed in that environment, so the tests exercise pure
# request/response logic without a live DB or mirai daemon pool.

# Resolve api_dir robustly so the file runs both under the full suite and a single-file
# testthat::test_file(), then source the shared fixtures.
if (exists("get_api_dir")) {
  api_dir <- get_api_dir()
} else {
  api_dir <- normalizePath(file.path(getwd(), "..", ".."), mustWork = FALSE)
  if (!file.exists(file.path(api_dir, "tests", "testthat", "job-endpoint-services-fixtures.R"))) {
    api_dir <- normalizePath(getwd(), mustWork = FALSE)
  }
}
# local = TRUE keeps the shared helpers in this test file's environment (as if defined
# inline) so `job_endpoint_source_service()` can still see the auto-loaded `get_api_dir`.
source(file.path(api_dir, "tests", "testthat", "job-endpoint-services-fixtures.R"), local = TRUE)

## -------------------------------------------------------------------##
## job-phenotype-submission-service.R
## -------------------------------------------------------------------##

# The service reads its matrix through the shared snapshot input builder, whose
# approved-reviews gate is covered in test-unit-phenotype-clustering-approved-guard.R.
job_endpoint_stub_phenotype_input <- function(env) {
  env$generate_phenotype_cluster_input <- function(categories = "Definitive") {
    testthat::expect_equal(categories, "Definitive")
    list(
      matrix = data.frame(Seizures = "yes", row.names = "1"),
      entity_gene_map = tibble::tibble(entity_id = 1L, hgnc_id = "HGNC:1", symbol = "GENE1")
    )
  }
}

test_that("phenotype clustering: duplicate job returns 409 with Location", {
  env <- job_endpoint_source_service("job-phenotype-submission-service.R")
  job_endpoint_stub_phenotype_input(env)
  env$check_duplicate_job <- function(...) list(duplicate = TRUE, existing_job_id = "dup-pheno")
  req <- list(user = list(user_id = NULL))
  res <- job_endpoint_fake_res()

  out <- env$svc_job_submit_phenotype_clustering(req, res)

  expect_equal(res$status, 409)
  expect_equal(out$error, "DUPLICATE_JOB")
  expect_match(res$headers[["Location"]], "/api/jobs/dup-pheno/status")
})

test_that("phenotype clustering: cache hit stores a completed job without calling create_job", {
  local_mocked_bindings(
    has_cache = function(f) function(...) TRUE,
    .package = "memoise"
  )
  env <- job_endpoint_source_service("job-phenotype-submission-service.R")
  job_endpoint_stub_phenotype_input(env)
  env$check_duplicate_job <- function(...) list(duplicate = FALSE)
  env$gen_mca_clust_obj_mem <- function(df) {
    tibble::tibble(cluster = 1L, identifiers = list(tibble::tibble(entity_id = "1")))
  }
  store_args <- NULL
  env$async_job_service_store_completed <- function(...) {
    store_args <<- list(...)
    tibble::tibble(job_id = "cached-pheno-1")
  }
  create_job_called <- FALSE
  env$create_job <- function(...) create_job_called <<- TRUE
  req <- list(user_id = 7L)
  res <- job_endpoint_fake_res()

  out <- env$svc_job_submit_phenotype_clustering(req, res)

  expect_false(create_job_called)
  expect_equal(res$status, 202)
  expect_equal(out$job_id, "cached-pheno-1")
  expect_equal(store_args$submitted_by, 7L)
})

test_that("phenotype clustering: capacity guard (503) then a cache miss under capacity (202)", {
  req <- list(user = list(user_id = NULL))

  env <- job_endpoint_source_service("job-phenotype-submission-service.R")
  job_endpoint_stub_phenotype_input(env)
  env$check_duplicate_job <- function(...) list(duplicate = FALSE)
  env$async_job_capacity_exceeded <- function(...) TRUE
  env$async_job_active_count <- function(...) 5L
  res <- job_endpoint_fake_res()
  out <- env$svc_job_submit_phenotype_clustering(req, res)
  expect_equal(res$status, 503)
  expect_equal(res$headers[["Retry-After"]], "60")
  expect_equal(out$error, "CAPACITY_EXCEEDED")

  env$async_job_capacity_exceeded <- function(...) FALSE
  create_job_params <- NULL
  env$create_job <- function(operation, params) {
    create_job_params <<- params
    list(job_id = "new-pheno-1", status = "accepted", estimated_seconds = 30)
  }
  res <- job_endpoint_fake_res()
  out <- env$svc_job_submit_phenotype_clustering(req, res)
  expect_equal(res$status, 202)
  expect_equal(res$headers[["Retry-After"]], "5")
  expect_equal(out$job_id, "new-pheno-1")
  # estimated_seconds is hardcoded to 60 for the new-submit response (matches
  # the original handler, which does not thread through create_job's value).
  expect_equal(out$estimated_seconds, 60)
  # The worker reads the tables itself; the row stores the request only.
  expect_equal(create_job_params, list(categories = "Definitive"))
})

test_that("phenotype clustering: admission throttle runs FIRST, before collecting tables", {
  # #535 S6 BLOCKER fix: the phenotype path otherwise reads five tables and
  # builds the MCA matrix before admission. A blocked caller must touch nothing.
  env <- job_endpoint_source_service("job-phenotype-submission-service.R")
  pool_touched <- FALSE
  env$generate_phenotype_cluster_input <- function(...) {
    pool_touched <<- TRUE
    stop("DB must not be touched when the throttle blocks")
  }
  create_job_called <- FALSE
  env$create_job <- function(...) {
    create_job_called <<- TRUE
    NULL
  }
  env$async_job_submit_admission_guard <- function(req, res) {
    res$status <- 429
    res$setHeader("Retry-After", "42")
    list(admitted = FALSE, response = list(error = "RATE_LIMITED", retry_after = 42L))
  }
  res <- job_endpoint_fake_res()
  out <- env$svc_job_submit_phenotype_clustering(list(user = list(user_id = NULL)), res)
  expect_equal(res$status, 429)
  expect_equal(out$error, "RATE_LIMITED")
  expect_false(pool_touched)
  expect_false(create_job_called)
})
