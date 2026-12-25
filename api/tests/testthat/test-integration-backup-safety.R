# Backup and restore safety: damaged archives, partial dumps, and the guard that
# allows only one backup or restore at a time.

library(testthat)

source_api_file("functions/backup-restore-filter.R", local = FALSE)
source_api_file("functions/backup-functions.R", local = FALSE)
`%||%` <- rlang::`%||%`

fake_db <- list(dbname = "db", host = "h", user = "u", password = "p", port = 3306L)

# Put a shell script called `name` first on the PATH.
local_command <- function(name, script, frame = parent.frame()) {
  dir <- withr::local_tempdir(.local_envir = frame)
  path <- file.path(dir, name)
  writeLines(c("#!/bin/sh", script), path)
  Sys.chmod(path, "0755")
  withr::local_path(dir, .local_envir = frame)
}

write_gzip <- function(path, lines) {
  con <- gzfile(path, "w")
  writeLines(lines, con)
  close(con)
}

test_that("a truncated archive is refused before the database is touched", {
  replayed <- withr::local_tempfile()
  local_command("mysql", sprintf("cat > '%s'", replayed))
  whole <- withr::local_tempfile(fileext = ".sql.gz")
  write_gzip(whole, c(sprintf("INSERT INTO t VALUES (%d, '%s');", 1:5000, "x"), "-- Dump completed"))

  expect_true(execute_restore(fake_db, whole)$success)
  expect_length(readLines(replayed), 5001)
  unlink(replayed)

  damaged <- withr::local_tempfile(fileext = ".sql.gz")
  writeBin(utils::head(readBin(whole, "raw", 1e7), -2000), damaged)
  result <- execute_restore(fake_db, damaged)
  expect_false(result$success)
  expect_match(result$error, "nothing was restored")
  expect_false(file.exists(replayed))
})

test_that("a .sql dump without its closing line is refused before the database is touched", {
  replayed <- withr::local_tempfile()
  local_command("mysql", sprintf("cat > '%s'", replayed))
  rows <- sprintf("INSERT INTO t VALUES (%d, '-- Dump \u00e4 completed');", 1:2000)
  whole <- withr::local_tempfile(fileext = ".sql")

  for (end in c("-- Dump completed on 2026-01-01  0:00:00", "-- Dump completed")) {
    writeLines(c(rows, end), whole)
    expect_true(execute_restore(fake_db, whole)$success)
  }
  expect_length(readLines(replayed), 2001)
  unlink(replayed)

  # Cut off between two statements, so what is left is valid SQL. And an empty file.
  for (kept in list(rows, character(0))) {
    writeLines(kept, whole)
    result <- execute_restore(fake_db, whole)
    expect_false(result$success)
    expect_match(result$error, "nothing was restored")
    expect_false(file.exists(replayed))
  }
})

test_that("a pipeline whose gunzip fails counts as failed", {
  # Damage that appears after the check, e.g. a disk error while reading.
  local_command("mysql", "cat > /dev/null")
  missing <- file.path(withr::local_tempdir(), "gone.sql.gz")
  command <- .backup_restore_command(fake_db, "/dev/null", missing, is_gzipped = TRUE)
  status <- suppressWarnings(system2("bash", c("-c", shQuote(command)), stderr = FALSE))
  expect_false(status == 0L)
})

test_that("a dump goes to disk and a failed one leaves no file", {
  dir <- withr::local_tempdir()
  output <- file.path(dir, "manual.sql")

  local_command("mysqldump", "echo 'CREATE TABLE t (id int);'")
  ok <- execute_mysqldump(fake_db, output, compress = FALSE, create_latest_link = FALSE)
  expect_true(ok$success)
  expect_equal(readLines(output), "CREATE TABLE t (id int);")

  local_command("mysqldump", c("echo 'CREATE TABLE half (id int);'", "echo 'lost connection' >&2", "exit 2"))
  failed <- execute_mysqldump(fake_db, output, compress = FALSE, create_latest_link = FALSE)
  expect_false(failed$success)
  expect_match(failed$error, "lost connection")
  expect_length(list.files(dir), 0)
})

test_that("a queued backup or restore blocks every further one", {
  env <- local_account_stack()
  for (file in c(
    "functions/async-job-repository.R", "functions/async-job-service.R",
    "functions/backup-functions.R", "services/backup-endpoint-service.R"
  )) {
    source_api_file(file, local = FALSE, envir = env)
  }
  env$check_active_job_by_type <- function(operation, params = NULL) {
    env$async_job_service_duplicate_by_type(operation)
  }
  env$file.exists <- function(...) TRUE
  created <- list()
  env$create_job <- function(operation, params, submitted_by = NULL, hash_payload = NULL) {
    created[[length(created) + 1L]] <<- list(operation = operation, submitted_by = submitted_by)
    list(job_id = "new")
  }
  busy <- DBI::dbGetQuery(env$pool, paste(
    "SELECT COUNT(*) AS n FROM async_jobs WHERE job_type LIKE 'backup%'",
    "AND status IN ('queued', 'running', 'cancel_requested')"
  ))$n
  skip_if(busy > 0, "another backup job is active in the test database")

  try_both <- function() {
    call <- function(fn, ...) {
      res <- make_mock_res()
      res$setHeader <- function(...) invisible(NULL)
      body <- fn(make_mock_req(user_id = 7L, argsBody = list(...)), res)
      c(res$status, body$error)
    }
    list(
      create = call(env$svc_backup_create),
      restore = call(env$svc_backup_restore, filename = "other.sql.gz")
    )
  }

  for (type in c("backup_create", "backup_restore")) {
    job_id <- paste0("zz-", type)
    DBI::dbExecute(env$pool, paste(
      "INSERT INTO async_jobs (job_id, job_type, queue_name, priority, status, request_hash,",
      "request_payload_json, submitted_at, scheduled_at, max_attempts)",
      "VALUES (?, ?, 'maintenance', 100, 'queued', ?, '{}', NOW(), NOW(), 1)"
    ), params = list(job_id, type, strrep(if (type == "backup_create") "a" else "b", 64)))
    outcome <- tryCatch(
      try_both(),
      finally = DBI::dbExecute(env$pool, "DELETE FROM async_jobs WHERE job_id = ?", params = list(job_id))
    )
    expect_equal(outcome$create[1], "409")
    expect_equal(outcome$restore[1], "409")
  }
  expect_length(created, 0)

  try_both()
  expect_equal(vapply(created, `[[`, "", "operation"), c("backup_create", "backup_restore"))
  expect_equal(created[[1]]$submitted_by, 7L)

  # Two requests at the same moment both see no active job. The first one stored
  # wins, although the file names differ.
  withr::defer(DBI::dbExecute(
    env$pool, "DELETE FROM async_jobs WHERE job_type LIKE 'backup%' AND submitted_by IS NULL AND status = 'queued'"
  ))
  env$check_active_job_by_type <- function(operation, params = NULL) list(duplicate = FALSE)
  env$create_job <- function(operation, params, submitted_by = NULL, hash_payload = NULL) {
    submitted <- env$async_job_service_submit(operation, params, hash_payload = hash_payload)
    list(job_id = submitted$job$job_id[[1]], duplicate = submitted$duplicate)
  }
  first <- try_both()
  expect_equal(c(first$create, first$restore), c(202, 202))
  Sys.sleep(1.1) # the file name of a backup holds the second
  second <- try_both()
  expect_equal(second$create, c("409", "BACKUP_IN_PROGRESS"))
  expect_equal(second$restore, c("409", "RESTORE_IN_PROGRESS"))
})
