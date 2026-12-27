# tests/testthat/test-unit-phenotype-clustering-approved-guard.R
#
# Guard (#3, Codex PR-2): the PUBLIC /api/jobs/phenotype_clustering/submit path
# builds its review set from ndd_entity_review. It must gate on
# review_approved == 1 (not is_primary alone), or a public clustering job — and
# the per-cluster phenotype stats it returns — leaks UNAPPROVED curation, the
# same class the served-snapshot path already gates.
#
# The endpoint, its service and the durable handler all read the input through
# generate_phenotype_cluster_input(), so the gate is checked there: once as a
# source scan of its callers, once by behaviour.

library(testthat)

read_api_source <- function(...) {
  paste(readLines(file.path(get_api_dir(), ...), warn = FALSE), collapse = "\n")
}

test_that("the public submit path and its handler use the shared, gated input builder", {
  expect_match(
    read_api_source("endpoints", "jobs_endpoints.R"),
    "svc_job_submit_phenotype_clustering", fixed = TRUE
  )
  service <- read_api_source("services", "job-phenotype-submission-service.R")
  expect_match(service, "generate_phenotype_cluster_input(", fixed = TRUE)
  expect_false(grepl("ndd_entity_review", service, fixed = TRUE))

  handlers <- read_api_source("functions", "async-job-handlers.R")
  expect_match(handlers, "generate_phenotype_cluster_input(", fixed = TRUE)
  expect_false(grepl('tbl("ndd_entity_review")', handlers, fixed = TRUE))
})

test_that("phenotype cluster input keeps only primary AND approved reviews", {
  skip_if_not_installed("dplyr")
  skip_if_not_installed("tidyr")
  library(dplyr)

  env <- new.env(parent = globalenv())
  for (file in c("syndromicity-registry.R", "syndromicity-classify.R", "analysis-phenotype-mca-prep.R", "analysis-phenotype-functions.R")) {
    source_api_file(file.path("functions", file), local = FALSE, envir = env)
  }
  tables <- list(
    ndd_entity_view = tibble::tibble(
      entity_id = 1:5, hgnc_id = paste0("HGNC:", 1:5), symbol = paste0("GENE", 1:5),
      hpo_mode_of_inheritance_term_name = "AD", ndd_phenotype = 1L, category = "Definitive"
    ),
    # Reviews 1-4 are primary and approved. Review 5 is primary but not approved,
    # reviews 6 and 7 are approved but not primary.
    ndd_entity_review = tibble::tibble(
      review_id = 1:7, entity_id = c(1:4, 1L, 2L, 5L),
      is_primary = c(1L, 1L, 1L, 1L, 1L, 0L, 0L), review_approved = c(1L, 1L, 1L, 1L, 0L, 1L, 1L)
    ),
    ndd_review_phenotype_connect = tibble::tibble(
      review_id = 1:7, entity_id = c(1:4, 1L, 2L, 5L), modifier_id = 1L, is_active = 1L,
      phenotype_id = c(
        "HP:0001249", "HP:0001249", "HP:0001256", "HP:0001256", "HP:0002342", "HP:0010864", "HP:0001249"
      )
    ),
    modifier_list = tibble::tibble(modifier_id = 1L, modifier_name = "present"),
    phenotype_list = tibble::tibble(
      phenotype_id = c("HP:0001249", "HP:0001256", "HP:0002342", "HP:0010864"),
      HPO_term = c("Intellectual disability", "ID, mild", "Unapproved term", "Superseded term")
    )
  )
  env$pool <- structure(list(), class = "approved_guard_pool")
  registerS3method("tbl", "approved_guard_pool", function(src, from, ...) tables[[from]],
                   envir = asNamespace("dplyr"))

  input <- env$generate_phenotype_cluster_input()

  expect_setequal(rownames(input$matrix), as.character(1:4))
  expect_true(all(c("Intellectual disability", "ID, mild") %in% names(input$matrix)))
  expect_false(any(c("Unapproved term", "Superseded term") %in% names(input$matrix)))
})
