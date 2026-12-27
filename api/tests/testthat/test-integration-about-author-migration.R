# Migration 059 from every state it can meet: the original schema, an earlier
# run that stopped half-way, and an already migrated database. It leaves the
# schema migrated, whatever happens.

library(testthat)

source_api_file("functions/migration-runner.R", local = FALSE)

apply_migration_059 <- function(conn) {
  path <- file.path(get_api_dir(), "..", "db", "migrations", "059_about_author_fk_and_empty_orcid.sql")
  sql <- paste(readLines(path, warn = FALSE), collapse = "\n")
  for (statement in split_sql_statements(sql)) {
    DBI::dbExecute(conn, statement, immediate = TRUE)
  }
}

author_keys <- function(conn) {
  DBI::dbGetQuery(conn, paste(
    "SELECT CONSTRAINT_NAME AS name, DELETE_RULE AS rule",
    "FROM INFORMATION_SCHEMA.REFERENTIAL_CONSTRAINTS",
    "WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'about_content'"
  ))
}

test_that("deleting an author keeps the published version, from any starting state", {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(conn))
  skip_if_not(all(vapply(c("user", "about_content"), DBI::dbExistsTable, logical(1), conn = conn)))
  run <- function(sql) DBI::dbExecute(conn, sql, immediate = TRUE)
  clean <- function() {
    run("DELETE FROM about_content WHERE version = 990059")
    run("DELETE FROM user WHERE user_name IN ('zz-059-a', 'zz-059-b')")
  }
  withr::defer({
    clean()
    apply_migration_059(conn)
  }, priority = "first")

  legacy_key <- paste(
    "ALTER TABLE about_content ADD FOREIGN KEY (user_id)",
    "REFERENCES user (user_id) ON DELETE CASCADE"
  )
  states <- list(
    original = function() {
      run("ALTER TABLE about_content DROP FOREIGN KEY fk_about_content_author")
      run(legacy_key)
    },
    half_done = function() run(legacy_key),
    migrated = function() NULL
  )

  for (state in names(states)) {
    clean()
    states[[state]]()
    run("INSERT INTO user (user_name, email, orcid) VALUES ('zz-059-a', 'zz-059-a@x.example', '')")
    run("INSERT INTO user (user_name, email, orcid) VALUES ('zz-059-b', 'zz-059-b@x.example', NULL)")
    run(paste(
      "INSERT INTO about_content (user_id, sections_json, version, status)",
      "SELECT user_id, '[]', 990059, 'published' FROM user WHERE user_name = 'zz-059-a'"
    ))

    apply_migration_059(conn)

    expect_equal(author_keys(conn), data.frame(name = "fk_about_content_author", rule = "SET NULL"), info = state)
    expect_equal(DBI::dbGetQuery(
      conn, "SELECT COUNT(*) AS n FROM user WHERE user_name LIKE 'zz-059-%' AND orcid IS NULL"
    )$n, 2, info = state)

    run("DELETE FROM user WHERE user_name = 'zz-059-a'")
    kept <- DBI::dbGetQuery(conn, "SELECT user_id FROM about_content WHERE version = 990059")
    expect_equal(nrow(kept), 1L, info = state)
    expect_true(is.na(kept$user_id), info = state)
  }
})
