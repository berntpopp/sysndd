# tests/testthat/test-endpoint-search.R
#
# Runs the four /search handlers against the real schema. The entity search
# itself is covered in more detail by test-unit-search-endpoints.R.

library(testthat)
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(stringr)
})

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/search-ranking.R", local = FALSE)

search_file_path <- function() file.path(get_api_dir(), "endpoints", "search_endpoints.R")

search_handler <- function(route, con) {
  path <- search_file_path()
  decorator <- grep(paste0("^#\\*\\s+@get\\s+", route, "\\s*$"), readLines(path, warn = FALSE))[[1]]
  parsed <- parse(path, keep.source = TRUE)
  starts <- vapply(attr(parsed, "srcref"), function(s) s[[1]], integer(1))
  env <- new.env()
  env$pool <- con
  eval(parsed[[which(starts > decorator)[[1]]]], envir = env)
}

search <- function(route, ...) {
  result <- NULL
  with_test_db_transaction({
    con <- getOption(".test_db_con")
    insert_public_entities(con)
    result <- search_handler(route, con)(...)
  })
  result
}

test_that("the four routes keep their parameters", {
  routes <- c("<searchterm>", "ontology/<searchterm>", "gene/<searchterm>", "inheritance/<searchterm>")
  flag <- c("helper", "tree", "tree", "tree")
  for (i in 1:4) {
    expect_equal(names(formals(search_handler(routes[i], NULL))), c("searchterm", flag[i], "limit", "offset"))
  }
})

test_that("an entity search returns flat rows or one column per hit", {
  flat <- search("<searchterm>", "FXA", helper = "false")
  expect_named(flat, c("entity_id", "search", "results", "searchdist", "link"))
  expect_true("FXA1" %in% flat$results)

  nested <- search("<searchterm>", "FXA")
  expect_equal(nrow(nested), 1L)
  expect_true("FXA1" %in% names(nested))
  expect_equal(nested$FXA1[[1]]$link, "/Genes/FXA1")
})

test_that("a disease search returns matches in both shapes", {
  tree <- search("ontology/<searchterm>", "Fixture syndrome (early onset), type 1", tree = "TRUE")
  expect_named(tree, c(
    "id", "label", "disease_ontology_id", "disease_ontology_name",
    "search", "searchdist"
  ))
  expect_equal(tree$id[1], "OMIM:999001_1")

  # The default shape
  nested <- search("ontology/<searchterm>", "OMIM:99900")
  expect_equal(nrow(nested), 1L)
  expect_setequal(names(nested), sprintf("OMIM:99900%d_1", 1:3))
  expect_equal(nested[["OMIM:999002_1"]][[1]]$disease_ontology_name, "Fixture syndrome 2")
})

test_that("a gene search returns matches in both shapes", {
  tree <- search("gene/<searchterm>", "FXB2", tree = TRUE)
  expect_named(tree, c("id", "label", "symbol", "name", "search", "searchdist"))
  expect_equal(tree$id, "HGNC:99002")

  nested <- search("gene/<searchterm>", "FXB2")
  expect_named(nested, "FXB2")
  expect_equal(nested$FXB2[[1]]$hgnc_id, "HGNC:99002")
})

test_that("an inheritance search returns matches in both shapes", {
  tree <- search("inheritance/<searchterm>", "fixture DOMINANT", tree = TRUE)
  expect_named(tree, c("id", "label", "search", "searchdist"))
  expect_equal(tree$id, "HP:9990006")
  expect_equal(tree$label, "Fixture dominant inheritance")

  nested <- search("inheritance/<searchterm>", "HP:999000")
  expect_setequal(names(nested), c("HP:9990006", "HP:9990007"))
  expect_equal(nested[["HP:9990007"]][[1]]$hpo_mode_of_inheritance_term_name, "Fixture recessive inheritance")
})

test_that("a search without a match returns no rows", {
  for (route in c("ontology/<searchterm>", "gene/<searchterm>", "inheritance/<searchterm>")) {
    expect_equal(nrow(search(route, "zzzzzz", tree = TRUE)), 0L, info = route)
    expect_no_error(search(route, "zzzzzz"))
  }
})

test_that("a search term longer than any name is a 400", {
  for (route in c("<searchterm>", "ontology/<searchterm>", "gene/<searchterm>", "inheritance/<searchterm>")) {
    expect_error(search(route, strrep("a", 501)), "too long", class = "error_400", info = route)
  }
})
