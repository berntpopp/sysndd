# tests/testthat/test-integration-rejected-live-report.R
#
# scripts/report-rejected-live-entries.R finds published rows that an earlier
# release rejected by mistake, and the documented way to restore them works.

source_curation_write_stack()

report_script <- function(conn) {
  script <- new.env(parent = globalenv())
  withr::with_dir(
    get_api_dir(), sys.source(file.path("scripts", "report-rejected-live-entries.R"), envir = script)
  )
  script$connect_database <- function() conn
  script
}

reject <- function(conn, f, kind, user_id = f$curator) {
  target <- if (kind == "status") {
    c("ndd_entity_status", "status_approved", "status_id")
  } else {
    c("ndd_entity_review", "review_approved", "review_id")
  }
  DBI::dbExecute(
    conn,
    sprintf("UPDATE %s SET %s = 0, approving_user_id = ? WHERE %s = ?", target[[1]], target[[2]], target[[3]]),
    params = list(user_id, f[[paste0("live_", kind)]])
  )
}

found <- function(script, conn, f) {
  rows <- script$rejected_live_entries(conn)
  rows[rows$entity_id == f$entity_id, ]
}

is_public <- function(conn, f) {
  DBI::dbGetQuery(
    conn, "SELECT COUNT(*) AS n FROM ndd_entity_status_approved_view WHERE entity_id = ?",
    params = list(f$entity_id)
  )$n == 1
}

test_that("a rejected live status is listed until the status is saved and approved again", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    script <- report_script(conn)
    expect_equal(nrow(found(script, conn, f)), 0L)

    reject(conn, f, "status")
    expect_false(is_public(conn, f))
    row <- found(script, conn, f)
    expect_equal(row$rejected, "status")
    expect_equal(as.integer(row$row_id), f$live_status)
    expect_equal(row$decided_by, "curation-test-curator")
    expect_equal(as.integer(row$draft_waiting), 0L)

    # The way documentation/09-deployment.qmd describes.
    saved <- curation_save_status(
      conn, f, list(status_id = f$live_status, category_id = 1L),
      user_id = f$curator, user_role = "Curator", re_review = FALSE
    )
    expect_equal(as.integer(saved$entry), f$live_status)
    expect_true(f$live_status %in% curation_pending_rows("status", conn = conn)$id)
    expect_equal(nrow(found(script, conn, f)), 0L)
    status_approve(f$live_status, f$curator, approved = TRUE, conn = conn)
    expect_true(is_public(conn, f))
    expect_equal(nrow(found(script, conn, f)), 0L)
  })
})

test_that("a rejected live review is listed with its text until another one is approved", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    script <- report_script(conn)
    reject(conn, f, "review")

    row <- found(script, conn, f)
    expect_equal(row$rejected, "review")
    expect_equal(row$synopsis, "Approved text.")
    expect_true(is_public(conn, f))

    draft <- curation_insert(
      conn, "ndd_entity_review",
      entity_id = f$entity_id, synopsis = "New text.", review_user_id = f$curator
    )
    expect_equal(as.integer(found(script, conn, f)$draft_waiting), 1L)
    review_approve(draft, f$curator, approved = TRUE, conn = conn)
    expect_equal(nrow(found(script, conn, f)), 0L)
  })
})

test_that("pending rows, dismissed drafts and deactivated entities are not listed", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    script <- report_script(conn)

    pending <- curation_seed(conn, 880101L)
    reject(conn, pending, "status", user_id = NA_integer_)
    dismissed <- curation_seed(conn, 880102L)
    curation_insert(
      conn, "ndd_entity_status",
      entity_id = dismissed$entity_id, category_id = 2L, status_user_id = dismissed$reviewer,
      approving_user_id = dismissed$curator
    )
    inactive <- curation_seed(conn, 880103L)
    reject(conn, inactive, "status")
    DBI::dbExecute(conn, "UPDATE ndd_entity SET is_active = 0 WHERE entity_id = 880103")

    for (f in list(pending, dismissed, inactive)) expect_equal(nrow(found(script, conn, f)), 0L)
  })
})

test_that("the script prints a summary, writes the report and refuses unknown options", {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  script <- report_script(conn)
  expect_error(script$main("--apply"), "Unknown argument")

  file <- withr::local_tempfile(fileext = ".csv")
  output <- capture.output(report <- script$main(paste0("--report=", file)))
  expect_match(output, "Nothing was changed", all = FALSE)
  expect_equal(names(utils::read.csv(file)), names(report))
})
