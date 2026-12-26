# tests/testthat/test-integration-curation-uniqueness-guard.R
#
# One active approved status and one primary approved review per entity, enforced
# by MySQL. The repair of existing duplicates is covered by
# scripts/ci-check-migration-rerun.R, because it needs a database of its own.

skip_if_missing_uniqueness_guard_schema <- function(con) {
  if (!DBI::dbExistsTable(con, "curation_uniqueness_repair_log")) {
    testthat::skip("Curation uniqueness guard not present in test database")
  }
}

with_uniqueness_guard_db <- function(code) {
  with_test_db_transaction({
    con <- getOption(".test_db_con")
    skip_if_missing_uniqueness_guard_schema(con)
    DBI::dbExecute(con, "SET FOREIGN_KEY_CHECKS = 0")
    code(con)
  })
}

test_that("an entity cannot have two active approved statuses", {
  with_uniqueness_guard_db(function(con) {
    insert <- function(active, approved) {
      DBI::dbExecute(
        con,
        "INSERT INTO ndd_entity_status (entity_id, category_id, status_user_id, is_active, status_approved)
         VALUES (987001, 1, 1, ?, ?)",
        params = list(active, approved)
      )
      DBI::dbGetQuery(con, "SELECT LAST_INSERT_ID() AS id")$id[[1]]
    }
    first <- insert(1L, 1L)
    expect_error(insert(1L, 1L), "uq_entity_status_active_approved")

    # Drafts and history stay unrestricted.
    pending <- insert(1L, 0L)
    insert(1L, 0L)
    insert(0L, 1L)
    insert(0L, 1L)

    # Approving a pending row works once the old one is inactive.
    approve <- "UPDATE ndd_entity_status SET is_active = 1, status_approved = 1 WHERE status_id = ?"
    expect_error(DBI::dbExecute(con, approve, params = list(pending)), "uq_entity_status_active_approved")
    DBI::dbExecute(con, "UPDATE ndd_entity_status SET is_active = 0 WHERE status_id = ?", params = list(first))
    expect_equal(DBI::dbExecute(con, approve, params = list(pending)), 1)
  })
})

test_that("an entity cannot have two primary approved reviews", {
  with_uniqueness_guard_db(function(con) {
    insert <- function(primary, approved) {
      DBI::dbExecute(
        con,
        "INSERT INTO ndd_entity_review (entity_id, synopsis, review_user_id, is_primary, review_approved)
         VALUES (987001, 'guard', 1, ?, ?)",
        params = list(primary, approved)
      )
    }
    insert(1L, 1L)
    expect_error(insert(1L, 1L), "uq_entity_review_primary_approved")
    expect_equal(insert(1L, 0L), 1)
    expect_equal(insert(1L, 0L), 1)
    expect_equal(insert(0L, 1L), 1)
    expect_equal(insert(0L, 1L), 1)
  })
})

test_that("the guard adds no column that a dump would contain", {
  with_uniqueness_guard_db(function(con) {
    generated <- DBI::dbGetQuery(con, "
      SELECT COLUMN_NAME FROM information_schema.COLUMNS
      WHERE TABLE_SCHEMA = DATABASE() AND GENERATION_EXPRESSION <> ''
        AND TABLE_NAME IN ('ndd_entity_status', 'ndd_entity_review')")
    expect_equal(nrow(generated), 0L)
  })
})
