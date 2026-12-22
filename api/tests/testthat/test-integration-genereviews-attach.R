# tests/testthat/test-integration-genereviews-attach.R
#
# Which GeneReviews references count as "linked" to an entity: those of its
# primary review, not those of drafts or superseded reviews.

library(dplyr)

source_curation_write_stack()
source_api_file("services/genereviews-service.R", local = FALSE)
genereviews_from_pmid <- function(...) TRUE
normalize_pubmed_ids <- function(ids) sub("^PMID:", "", ids)
new_publication <- function(...) list(status = 200)

# The service uses the global pool; send that to the test transaction.
pooled_query <- db_execute_query
pooled_statement <- db_execute_statement
db_execute_query <- function(sql, params = list(), conn = NULL) {
  pooled_query(sql, params, conn = conn %||% getOption(".test_db_con"))
}
db_execute_statement <- function(sql, params = list(), conn = NULL) {
  pooled_statement(sql, params, conn = conn %||% getOption(".test_db_con"))
}

test_that("a reference that an approved edit removed can be attached again", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    test_env <- environment(svc_genereviews_attach_to_entity)
    assign("pool", conn, envir = test_env)
    withr::defer(rm("pool", envir = test_env))
    f <- curation_seed(conn)
    DBI::dbExecute(
      conn, "UPDATE ndd_review_publication_join SET publication_type = 'gene_review'
             WHERE review_id = ?", params = list(f$live_review)
    )
    linked <- function() {
      links <- svc_genereviews_existing_links()
      links$publication_id[links$entity_id == f$entity_id]
    }
    attach <- function() svc_genereviews_attach_to_entity(f$entity_id, f$publication_id)
    expect_equal(linked(), f$publication_id)
    expect_match(attach()$message, "already linked")

    draft <- curation_insert(
      conn, "ndd_entity_review", entity_id = f$entity_id, synopsis = "Without the chapter.",
      review_user_id = f$curator, is_primary = 0L, review_approved = 0L
    )
    svc_approval_review_approve(draft, f$curator, TRUE, conn)
    expect_length(linked(), 0L)

    attached <- attach()
    expect_equal(attached$status, 200)
    expect_equal(attached$review_id, draft)
    expect_equal(curation_review_content(conn, draft)$publications$publication_id, f$publication_id)
    expect_equal(linked(), f$publication_id)
    expect_match(attach()$message, "already linked")
  })
})
