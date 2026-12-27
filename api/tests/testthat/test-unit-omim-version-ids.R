# test-unit-omim-version-ids.R
#
# Entities reference disease_ontology_id_version, so ontology_assign_versions()
# must never let an id change its gene or inheritance.

library(testthat)

source_api_file("functions/omim-functions.R", local = FALSE)

rows <- function(gene, mode = "AD", name = "D", id = "OMIM:1", version = NULL) {
  out <- tibble::tibble(
    disease_ontology_id = id, hgnc_id = gene,
    disease_ontology_name = name, hpo_mode_of_inheritance_term = mode
  )
  out$disease_ontology_id_version <- version
  out
}

test_that("diseases without an existing id are numbered as before", {
  new <- rows(c("G1", "G2", "G3"), id = c("OMIM:1", "OMIM:1", "OMIM:2"))
  expected <- c("OMIM:1_1", "OMIM:1_2", "OMIM:2")
  expect_equal(ontology_assign_versions(new), expected)
  expect_equal(ontology_assign_versions(new, rows("G1", id = "OMIM:9", version = "OMIM:9")), expected)
  expect_equal(ontology_assign_versions(new, rows(character(), id = character(), version = character())), expected)
})

test_that("existing rows keep their ids and new rows are appended", {
  current <- rows(c("G5", "G6"), version = c("OMIM:1_1", "OMIM:1_2"))
  expect_equal(
    ontology_assign_versions(rows(c("G1", "G5", "G6", "G7")), current),
    c("OMIM:1_3", "OMIM:1_1", "OMIM:1_2", "OMIM:1_4")
  )
  # A row that left does not free its number, and the last one keeps its suffix.
  expect_equal(ontology_assign_versions(rows("G6"), current), "OMIM:1_2")
  expect_equal(ontology_assign_versions(rows("G9"), current), "OMIM:1_3")
})

test_that("an id without suffix stays when the disease gets a second row", {
  current <- rows("G5", version = "OMIM:1")
  expect_equal(ontology_assign_versions(rows(c("G1", "G5")), current), c("OMIM:1_2", "OMIM:1"))
  expect_equal(ontology_assign_versions(rows("G5", c("AD", "AR")), current), c("OMIM:1", "OMIM:1_2"))
})

test_that("a renamed or refined row keeps its id when there is only one candidate", {
  current <- rows(c("G1", "G2"), version = c("OMIM:1_1", "OMIM:1_2"), name = c("Old", "Other"))
  expect_equal(
    ontology_assign_versions(rows(c("G1", "G2"), name = c("New", "Other")), current),
    c("OMIM:1_1", "OMIM:1_2")
  )
  no_mode <- rows("G1", NA_character_, version = "OMIM:1")
  expect_equal(ontology_assign_versions(rows("G1", "AD"), no_mode), "OMIM:1")
  expect_equal(ontology_assign_versions(rows("G1", NA_character_), rows("G1", version = "OMIM:1")), "OMIM:1")
  # Two candidates: which one the entity meant is unknown.
  expect_equal(
    ontology_assign_versions(rows("G1", c("AD", "AR")), no_mode), c("OMIM:1_2", "OMIM:1_3")
  )
})

test_that("another gene or inheritance never takes over an id", {
  current <- rows("G1", version = "OMIM:1")
  expect_equal(ontology_assign_versions(rows("G2"), current), "OMIM:1_2")
  expect_equal(ontology_assign_versions(rows("G1", "AR"), current), "OMIM:1_2")
})

test_that("of two ids for the same row the lowest one is kept", {
  current <- rows(c("G1", "G1", "G2"), version = c("OMIM:1_10", "OMIM:1_2", "OMIM:1_1"))
  expect_equal(ontology_assign_versions(rows(c("G1", "G2", "G3")), current), c("OMIM:1_2", "OMIM:1_1", "OMIM:1_11"))
})

test_that("an id does not move to another gene by way of a release without a gene", {
  symbols <- tibble::tibble(symbol = c("A", "B"), hgnc_id = c("G1", "G2"))
  modes <- tibble::tibble(
    hpo_mode_of_inheritance_term_name = "Autosomal dominant inheritance", hpo_mode_of_inheritance_term = "AD"
  )
  release <- function(symbol, mode, existing) {
    parsed <- tibble::tibble(
      Approved_Symbol = symbol, disease_ontology_name = "D", disease_ontology_id = "OMIM:1",
      hpo_mode_of_inheritance_term_name = mode
    )
    build_omim_from_genemap2(parsed, symbols, modes, existing)
  }
  first <- release("A", "Autosomal dominant", NULL)
  blank <- release(NA_character_, NA_character_, first)
  expect_equal(blank$disease_ontology_id_version, "OMIM:1")
  expect_equal(blank$hgnc_id, "G1")
  expect_equal(blank$hpo_mode_of_inheritance_term, "AD")
  expect_equal(release("B", "Autosomal dominant", blank)$disease_ontology_id_version, "OMIM:1_2")
  expect_equal(release("A", "Autosomal dominant", blank)$disease_ontology_id_version, "OMIM:1")
})
