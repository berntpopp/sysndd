# tests/testthat/test-integration-backup-restore-filter.R
#
# A dump of a table with generated columns must restore completely. mariadb-dump
# writes the values of such columns, and MySQL rejects them (ERROR 3105).
# fixtures/dumps holds the same table as written by mariadb-dump and by mysqldump.

library(testthat)

source_api_file("functions/backup-restore-filter.R", local = FALSE)
source_api_file("functions/backup-functions.R", local = FALSE)
`%||%` <- rlang::`%||%`

dump_fixture <- function(name) testthat::test_path("fixtures", "dumps", name)

# Filters part of a dump. The closing line is added, because the filter needs it.
filter_lines <- function(lines, args = character()) {
  end <- "-- Dump completed"
  input <- withr::local_tempfile(lines = c(lines, end))
  output <- suppressWarnings(system2(
    "awk", c(args, "-f", shQuote(.backup_restore_filter_path()), shQuote(input)),
    stdout = TRUE, stderr = FALSE
  ))
  output[output != end]
}

test_that("dumps of both tools restore the rows and the generated columns", {
  skip_if_no_test_db()
  skip_if(!nzchar(Sys.which("mysql")), "mysql client not installed")
  con <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(con))
  drop <- function() DBI::dbExecute(con, "DROP TABLE IF EXISTS zz_restore_generated")
  withr::defer(drop(), priority = "first")

  definitions <- lapply(c("mariadb-dump.sql", "mysqldump.sql"), function(name) {
    drop()
    gzipped <- withr::local_tempfile(fileext = ".sql.gz")
    out <- gzfile(gzipped, "wb")
    writeLines(readLines(dump_fixture(name), warn = FALSE), out, useBytes = TRUE)
    close(out)

    result <- execute_restore(get_test_config(), gzipped)
    expect_true(result$success, info = paste(name, result$error))
    rows <- DBI::dbGetQuery(
      con, "SELECT id, state, hash, active_hash, hidden_key FROM zz_restore_generated ORDER BY id"
    )
    expect_equal(rows$state, c("queued", "it's", "GENERATED ALWAYS AS ("))
    expect_equal(rows$active_hash, c("aaaa", NA, NA))
    expect_equal(rows$hidden_key, c("aaaa-)", "bbbb-)", "cccc-)"))
    expect_false("hidden_key" %in% names(DBI::dbGetQuery(con, "SELECT * FROM zz_restore_generated")))

    # MySQL computes the values again after the restore.
    DBI::dbExecute(con, "UPDATE zz_restore_generated SET state = 'it''s' WHERE id = 1")
    expect_true(is.na(DBI::dbGetQuery(con, "SELECT active_hash FROM zz_restore_generated WHERE id = 1")[[1]]))
    DBI::dbGetQuery(con, "SHOW CREATE TABLE zz_restore_generated")[[2]]
  })
  expect_identical(definitions[[1]], definitions[[2]])
  expect_match(definitions[[1]], "STORED NOT NULL /\\*!80023 INVISIBLE \\*/ COMMENT 'generated, too'")
})

test_that("a dump that cannot be converted is refused before the client starts", {
  dir <- withr::local_tempdir()
  called <- file.path(dir, "called")
  writeLines(c("#!/bin/sh", sprintf("touch '%s'", called)), file.path(dir, "mysql"))
  Sys.chmod(file.path(dir, "mysql"), "0755")
  withr::local_path(dir)

  dump <- readLines(dump_fixture("mariadb-dump.sql"), warn = FALSE)
  virtual <- withr::local_tempfile(fileext = ".sql")
  writeLines(sub("[)] STORED,$", ") VIRTUAL,", dump), virtual)
  cut <- withr::local_tempfile(fileext = ".sql")
  # Keep the closing line, or the completeness check refuses the file first.
  writeLines(c(utils::head(dump, grep("^CREATE TABLE", dump) + 2L), "-- Dump completed"), cut)

  db <- list(dbname = "db", host = "h", user = "u", password = "p", port = 3306L)
  for (path in c(virtual, cut)) {
    result <- execute_restore(db, path)
    expect_false(result$success)
    expect_match(result$error, "nothing was changed: restore filter: .*zz_restore_generated")
  }
  # The dump tool died between two statements, and gzip closed the file correctly.
  incomplete <- withr::local_tempfile(fileext = ".sql.gz")
  con <- gzfile(incomplete, "w")
  writeLines(grep("^-- Dump completed", dump, value = TRUE, invert = TRUE), con)
  close(con)
  result <- execute_restore(db, incomplete)
  expect_false(result$success)
  expect_match(result$error, "nothing was changed: restore filter: .*Dump completed")
  expect_false(file.exists(called))
})

test_that("DEFINER clauses can be replaced or removed without losing SQL SECURITY", {
  dump <- c(
    "/*!50013 DEFINER=`app`@`10.0.%` SQL SECURITY INVOKER */",
    "CREATE DEFINER=`app`@`10.0.%` PROCEDURE `p`()",
    "INSERT INTO `t` VALUES ('DEFINER=`app`@`10.0.%`');"
  )
  expect_equal(filter_lines(dump), dump)
  expect_equal(filter_lines(dump, c("-v", "definer=strip")), c(
    "/*!50013  SQL SECURITY INVOKER */", "CREATE  PROCEDURE `p`()", dump[[3]]
  ))
  expect_equal(filter_lines(dump, c("-v", shQuote("definer=`root`@`%`"))), c(
    "/*!50013 DEFINER=`root`@`%` SQL SECURITY INVOKER */",
    "CREATE DEFINER=`root`@`%` PROCEDURE `p`()", dump[[3]]
  ))
})

test_that("every generated column of the schema survives the filter", {
  skip_if_no_test_db()
  con <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(con))
  generated <- DBI::dbGetQuery(con, "
    SELECT TABLE_NAME AS table_name, COUNT(*) AS n FROM information_schema.COLUMNS
    WHERE TABLE_SCHEMA = DATABASE() AND GENERATION_EXPRESSION <> ''
      AND TABLE_NAME NOT LIKE 'zz%' GROUP BY TABLE_NAME")
  skip_if(nrow(generated) == 0L, "schema not present in test database")

  for (i in seq_len(nrow(generated))) {
    name <- generated$table_name[[i]]
    create <- DBI::dbGetQuery(con, sprintf("SHOW CREATE TABLE `%s`", name))[[2]]
    out <- filter_lines(c(strsplit(create, "\n")[[1]], ";"))
    alter <- grep("^ALTER TABLE", out, value = TRUE)
    # A VIRTUAL column stops here: declare it STORED, or teach the filter.
    expect_length(alter, 1L)
    expect_equal(lengths(regmatches(alter, gregexpr("MODIFY COLUMN", alter))), as.integer(generated$n[[i]]), info = name)
    expect_false(any(grepl("GENERATED ALWAYS", setdiff(out, alter))), info = name)
  }
})
