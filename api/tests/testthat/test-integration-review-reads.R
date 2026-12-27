# tests/testthat/test-integration-review-reads.R
#
# GET /review/<id>/{phenotypes,variation,publications} against the real schema:
# the filter runs in MySQL, so the endpoint must not fetch whole tables.

library(dplyr)
library(stringr)

source_curation_write_stack()

# The handler that follows a given decorator line of review_endpoints.R.
review_handler <- function(route, pool) {
  path <- file.path(get_api_dir(), "endpoints", "review_endpoints.R")
  line <- which(readLines(path, warn = FALSE) == paste("#* @get", route))
  parsed <- parse(path, keep.source = TRUE)
  starts <- vapply(attr(parsed, "srcref"), `[[`, integer(1), 1L)
  env <- new.env(parent = globalenv())
  env$require_role <- function(...) invisible(TRUE)
  env$pool <- pool
  eval(parsed[[which(starts > line)[[1L]]]], envir = env)
}

test_that("per-review reads return the requested reviews only", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    a <- curation_seed(conn, 880101L)
    b <- curation_seed(conn, 880102L)
    unrelated <- curation_seed(conn, 880103L)
    # An inactive row is not part of the review.
    curation_insert(
      conn, "ndd_review_phenotype_connect", review_id = a$live_review, entity_id = a$entity_id,
      phenotype_id = a$phenotype_2, modifier_id = 1L, is_active = 0L
    )
    expected <- list(
      "/<review_id_requested>/phenotypes" = c("phenotype_id", a$phenotype_id),
      "/<review_id_requested>/variation" = c("vario_id", a$vario_id),
      "/<review_id_requested>/publications" = c("publication_id", a$publication_id)
    )
    for (route in names(expected)) {
      handler <- review_handler(route, conn)
      column <- expected[[route]][[1L]]

      one <- handler(list(), list(), as.character(a$live_review))
      expect_equal(one$review_id, a$live_review, info = route)
      expect_equal(one$entity_id, a$entity_id, info = route)
      expect_equal(one[[column]], expected[[route]][[2L]], info = route)
      expect_false("review_entity_id" %in% names(one), info = route)

      two <- handler(list(), list(), paste0(a$live_review, "%2C", b$live_review))
      expect_setequal(two$review_id, c(a$live_review, b$live_review))
      expect_equal(nrow(handler(list(), list(), "0")), 0L)
    }
  })
})
