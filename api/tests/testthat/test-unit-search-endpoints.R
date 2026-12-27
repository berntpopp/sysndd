# Behavioural test for GET /api/search/<searchterm>: runs the real handler
# against a stubbed ndd_entity_view, no database needed.

library(testthat)

source_api_file("functions/search-ranking.R", local = FALSE)

run_entity_search <- function(searchterm, helper = FALSE, view = NULL) {
  for (pkg in c("dplyr", "tidyr", "stringr", "stringdist")) skip_if_not_installed(pkg)
  suppressPackageStartupMessages({
    library(dplyr)
    library(tidyr)
    library(stringr)
    library(stringdist)
  })

  env <- new.env()
  env$pool <- "STUB_POOL"
  env$tbl <- function(src, name) {
    view %||% tibble::tibble(
      entity_id = c(1848L, 184L, 1849L),
      hgnc_id = c("HGNC:1", "HGNC:2", "HGNC:3"),
      symbol = c("AAA1", "BBB2", "CCC3"),
      disease_ontology_id_version = c("OMIM:1", "OMIM:2", "OMIM:3"),
      disease_ontology_name = c("Disease one", "Disease two", "Disease three")
    )
  }

  file_path <- file.path(get_api_dir(), "endpoints", "search_endpoints.R")
  src <- readLines(file_path, warn = FALSE)
  dec_line <- grep("^#\\*\\s+@get\\s+<searchterm>\\s*$", src)[[1L]]
  parsed <- parse(file_path, keep.source = TRUE)
  starts <- vapply(attr(parsed, "srcref"), function(s) s[[1L]], integer(1))
  handler <- eval(parsed[[which(starts > dec_line)[[1L]]]], envir = env)

  handler(searchterm, helper = helper)
}

test_that("an exact numeric entity id returns only that entity", {
  result <- run_entity_search("1848")

  expect_equal(nrow(result), 1L)
  expect_equal(result$search, "entity_id")
  expect_equal(result$link, "/Entities/1848")
})

test_that("an exact symbol hit still returns a single row", {
  result <- run_entity_search("BBB2")

  expect_equal(nrow(result), 1L)
  expect_equal(result$link, "/Genes/BBB2")
})

test_that("values shared by many entities take one place in the result", {
  view <- tibble::tibble(
    entity_id = 1:42,
    hgnc_id = c(rep("HGNC:1", 40), "HGNC:2", "HGNC:3"),
    symbol = c(rep("GRIN2B", 40), "GRIN2A", "GRIN1"),
    disease_ontology_id_version = sprintf("OMIM:%06d", 1:42),
    disease_ontology_name = sprintf("Disease %d", 1:42)
  )
  result <- run_entity_search("GRIN2", view = view)
  expect_equal(anyDuplicated(result[c("search", "results")]), 0L)
  expect_true(all(c("GRIN2A", "GRIN2B", "GRIN1") %in% result$results))
  # A repeated value points at its first entity.
  expect_equal(result$entity_id[result$results == "GRIN2B"], 1L)

  nested <- run_entity_search("GRIN2", helper = TRUE, view = view)
  expect_equal(nrow(nested$GRIN2B[[1]]), 1L)
  expect_named(nested$GRIN2B[[1]], c("entity_id", "search", "searchdist", "link"))
})

test_that("links are encoded for each value on its own", {
  view <- tibble::tibble(
    entity_id = 1:2, hgnc_id = c("HGNC:1", "HGNC:2"), symbol = c("AAA1", "BBB2"),
    disease_ontology_id_version = c("OMIM:1", "OMIM:2"),
    disease_ontology_name = c("Rett syndrome/variant", "Other")
  )
  result <- run_entity_search("Rett syndrome", view = view)
  expect_equal(result$link[1], "/Ontology/Rett%20syndrome%2Fvariant")
})
