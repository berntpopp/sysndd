# db/C_Rcommands_set-table-connections.R holds copies of read views, and
# `make db-views-rebuild` replays them. A copy that misses a later migration would
# silently undo it, for example by showing inactive entities again. Each copy is
# created under another name and compared with the migrated view, as MySQL stores it.

library(testthat)

scripted_views <- function(path) {
  source <- paste(readLines(path, warn = FALSE), collapse = "\n")
  pattern <- "(?s)\"CREATE OR REPLACE VIEW (?:`sysndd_db`\\.)?`(\\w+)` AS\\s(.*?);?\"\\)"
  found <- regmatches(source, gregexpr(pattern, source, perl = TRUE))[[1]]
  stats::setNames(
    sub(pattern, "\\2", found, perl = TRUE),
    sub(pattern, "\\1", found, perl = TRUE)
  )
}

test_that("the scripted views equal the migrated ones", {
  path <- file.path(get_api_dir(), "..", "db", "C_Rcommands_set-table-connections.R")
  skip_if_not(file.exists(path), "db/ is not mounted")
  skip_if_no_test_db()
  con <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(con))
  definition <- function(view) {
    DBI::dbGetQuery(con, "SELECT VIEW_DEFINITION AS body FROM information_schema.VIEWS
      WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = ?", params = list(view))$body
  }
  skip_if(length(definition("ndd_entity_view")) == 0L, "schema not present in test database")

  views <- scripted_views(path)
  # Some views exist only in databases older than the migrations.
  migrated <- Filter(function(view) length(definition(view)) == 1L, names(views))
  expect_true(all(
    c("ndd_entity_view", "ndd_database_comparison_view", "ndd_review_variant_connect_view") %in% migrated
  ))

  drop <- function() DBI::dbExecute(con, "DROP VIEW IF EXISTS zz_scripted_view")
  withr::defer(drop(), priority = "first")
  for (view in migrated) {
    drop()
    # Unqualified names resolve in the test database.
    body <- gsub("`?sysndd_db`?\\.", "", views[[view]])
    DBI::dbExecute(con, paste("CREATE VIEW zz_scripted_view AS", body))
    expect_identical(definition("zz_scripted_view"), definition(view), label = view)
  }
})
