# tests/testthat/test-integration-curation-concurrency.R
#
# Curation writes that overlap in time, on real connections. The fixtures are
# committed (another connection could not see them otherwise) and deleted at the
# end of each test.

source_curation_write_stack()
genereviews_from_pmid <- function(...) FALSE

saved_id <- function(result) as.integer(result$entry$review_id[[1L]])

pending_draft <- function(conn, f, synopsis = "Pending.") {
  curation_insert(
    conn, "ndd_entity_review",
    entity_id = f$entity_id, synopsis = synopsis, review_user_id = f$reviewer,
    is_primary = 0L, review_approved = 0L
  )
}

# Hold the entity the way a running curation write does.
hold_entity <- function(conn, entity_id) {
  DBI::dbBegin(conn)
  DBI::dbGetQuery(
    conn, "SELECT entity_id FROM ndd_entity WHERE entity_id = ? FOR UPDATE", params = list(entity_id)
  )
}

test_that("two simultaneous first saves in a re-review produce one draft", {
  skip_if_missing_curation_schema()
  skip_on_os("windows")
  entity_id <- 880999L
  committed <- curation_seed_committed(entity_id)
  setup <- committed$conn
  f <- committed$seeds[[1L]]

  hold_entity(setup, entity_id)
  jobs <- lapply(c("From tab A.", "From tab B."), function(text) {
    curation_in_child(function(pool) {
      review <- saved_id(curation_save_review(pool, f, text))
      status <- curation_save_status(pool, f, list(status_id = f$live_status, category_id = 2L))$entry
      c(review = review, status = status)
    })
  })
  Sys.sleep(2)
  DBI::dbCommit(setup)
  results <- parallel::mccollect(jobs)

  for (result in results) expect_type(result, "integer")
  expect_identical(results[[1L]], results[[2L]])
  expect_equal(nrow(curation_pending_rows("review", entity_id, setup)), 1L)
  expect_equal(nrow(curation_pending_rows("status", entity_id, setup)), 1L)
  expect_equal(curation_review(setup, f$live_review)$review_approved, 1L)
  expect_equal(curation_link(setup, f$re_review)$review_id, results[[1L]][["review"]])
})

test_that("a save and an approval of one entity wait for the write that is already running", {
  skip_if_missing_curation_schema()
  skip_on_os("windows")
  entity_id <- 880999L
  committed <- curation_seed_committed(entity_id)
  setup <- committed$conn
  f <- committed$seeds[[1L]]
  draft <- pending_draft(setup, f)

  hold_entity(setup, entity_id)
  jobs <- list(
    curation_in_child(function(pool) {
      svc_approval_review_approve(draft, f$curator, TRUE, pool)$status
    }),
    curation_in_child(function(pool) {
      curation_save_review(
        pool, f, "Edited meanwhile.", review_id = draft,
        user_id = f$curator, user_role = "Curator", re_review = FALSE
      )$status
    })
  )
  # Neither may finish before this transaction ends.
  expect_null(parallel::mccollect(jobs, wait = FALSE, timeout = 3))
  DBI::dbCommit(setup)
  results <- parallel::mccollect(jobs)

  expect_equal(as.integer(unlist(results)), c(200L, 200L))
  reviews <- DBI::dbGetQuery(
    setup, "SELECT * FROM ndd_entity_review WHERE entity_id = ? ORDER BY review_id",
    params = list(entity_id)
  )
  expect_equal(reviews$review_id[reviews$is_primary == 1L], draft)
  # Saved first: the edit was approved. Approved first: the edit is a new draft.
  edited <- reviews[reviews$synopsis == "Edited meanwhile.", ]
  expect_equal(nrow(edited), 1L)
  expect_equal(edited$review_approved == 1L, edited$review_id == draft)
})

test_that("approving a re-review does not block the re-reviews of other entities", {
  skip_if_missing_curation_schema()
  ids <- c(880997L, 880998L, 880999L)
  committed <- curation_seed_committed(ids)
  setup <- committed$conn
  seeds <- committed$seeds
  # The first part is a new draft, the others are still the live row: approving
  # them goes through both places that close a re-review.
  drafts <- c(pending_draft(setup, seeds[[1L]]), seeds[[2L]]$live_review, seeds[[3L]]$live_review)
  for (i in seq_along(ids)) {
    DBI::dbExecute(
      setup, "UPDATE re_review_entity_connect SET review_id = ?, re_review_submitted = 1
              WHERE re_review_entity_id = ?", params = list(drafts[[i]], seeds[[i]]$re_review)
    )
  }

  connections <- lapply(ids, function(id) get_test_db_connection())
  # Closing a connection rolls its open transaction back.
  withr::defer(for (conn in connections) DBI::dbDisconnect(conn))
  for (i in seq_along(ids)) {
    conn <- connections[[i]]
    DBI::dbExecute(conn, "SET SESSION innodb_lock_wait_timeout = 1")
    DBI::dbBegin(conn)
    # The previous approvals are still open and hold their locks.
    result <- svc_re_review_approve(
      seeds[[i]]$re_review, FALSE, TRUE, seeds[[i]]$curator, new.env(), conn
    )
    expect_true(result$review_approved)
  }
})

test_that("a batch whose number was taken meanwhile gets the next one", {
  skip_if_missing_curation_schema()
  skip_on_os("windows")
  entity_id <- 880999L
  committed <- curation_seed_committed(entity_id)
  setup <- committed$conn
  f <- committed$seeds[[1L]]
  taken <- as.integer(DBI::dbGetQuery(
    setup, "SELECT GREATEST((SELECT MAX(re_review_batch) FROM re_review_entity_connect),
              (SELECT COALESCE(MAX(re_review_batch), 0) FROM re_review_batch_info)) + 1 AS n"
  )$n)
  withr::defer(DBI::dbExecute(
    setup, "DELETE FROM re_review_batch_info WHERE re_review_batch IN (?, ?)",
    params = list(taken, taken + 1L)
  ))

  DBI::dbBegin(setup)
  curation_insert(setup, "re_review_batch_info", re_review_batch = taken, batch_name = "First")
  job <- curation_in_child(function(pool) {
    entities <- data.frame(
      entity_id = entity_id, status_id = f$live_status, review_id = f$live_review
    )
    re_review_batch_transaction(function(conn) {
      re_review_batch_insert(entities, "Second", NULL, conn)
    }, pool = pool)
  })
  Sys.sleep(2)
  DBI::dbCommit(setup)

  expect_equal(parallel::mccollect(job)[[1L]], taken + 1L)
  names <- DBI::dbGetQuery(
    setup, "SELECT batch_name FROM re_review_batch_info WHERE re_review_batch >= ?
            ORDER BY re_review_batch", params = list(taken)
  )$batch_name
  expect_equal(names, c("First", "Second"))
})
