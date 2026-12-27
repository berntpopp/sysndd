# Jobs that come back with a restored dump, using a real dump and a real restore.
#
# The dump holds only the two job tables, so the rest of the test database is not
# replaced. The restore commits, so rows carry a prefix and are deleted.

library(testthat)

local_restore_stack <- function(frame = parent.frame()) {
  env <- local_account_stack(frame)
  for (file in c(
    "functions/async-job-repository.R", "functions/async-job-service.R",
    "functions/async-job-payload-scrub.R", "functions/async-job-restore-cleanup.R",
    "functions/async-job-maintenance-handlers.R", "functions/backup-functions.R"
  )) {
    source_api_file(file, local = FALSE, envir = env)
  }
  # Helpers of execute_restore() that live in files of their own.
  for (file in Sys.glob(file.path(get_api_dir(), "functions", "backup-restore-*.R"))) {
    sys.source(file, envir = env)
  }
  config <- get_test_config()
  env$async_job_worker_db_config <- function(...) {
    list(
      dbname = config$dbname, host = config$host, user = config$user,
      password = config$password, port = as.integer(config$port)
    )
  }
  env$.async_job_progress_reporter <- function(job_id) function(...) invisible(NULL)
  clean <- function() DBI::dbExecute(env$pool, "DELETE FROM async_jobs WHERE job_id LIKE 'zz-rst-%'")
  clean()
  withr::defer(clean(), envir = frame, priority = "first")
  env
}

seed_job <- function(env, name, type, status, claimed = FALSE, minutes_ago = 5, ...) {
  values <- utils::modifyList(list(
    job_id = paste0("zz-rst-", name), job_type = type, status = status,
    request_hash = digest::digest(name, "sha256"), request_payload_json = "{}", max_attempts = 1L
  ), list(...))
  DBI::dbExecute(
    env$pool,
    sprintf(
      paste(
        "INSERT INTO async_jobs (%s, submitted_at, scheduled_at, started_at, claim_token, claim_expires_at)",
        "VALUES (%s, NOW(6) - INTERVAL %d MINUTE, NOW(6) + INTERVAL 1 DAY, %s)"
      ),
      paste(names(values), collapse = ", "), paste(rep("?", length(values)), collapse = ", "), minutes_ago,
      if (claimed) {
        sprintf("NOW(6) - INTERVAL %d MINUTE, 'token-%s', NOW(6) + INTERVAL 15 MINUTE", minutes_ago, name)
      } else {
        "NULL, NULL, NULL"
      }
    ),
    params = unname(values)
  )
}

job_rows <- function(env) {
  rows <- DBI::dbGetQuery(env$pool, "SELECT * FROM async_jobs WHERE job_id LIKE 'zz-rst-%'")
  rownames(rows) <- sub("zz-rst-", "", rows$job_id)
  rows
}

finish <- function(env, names, status = "completed") {
  for (name in names) {
    DBI::dbExecute(
      env$pool,
      paste(
        "UPDATE async_jobs SET status = ?, claim_token = NULL, claim_expires_at = NULL,",
        "next_attempt_at = NULL WHERE job_id = ?"
      ),
      params = list(status, paste0("zz-rst-", name))
    )
  }
}

dump_job_tables <- function(env, path) {
  config <- env$async_job_worker_db_config()
  option_file <- env$.backup_write_option_file(config)
  on.exit(unlink(option_file))
  status <- system2(
    "mysqldump", c(env$.backup_mysqldump_args(config, option_file), "async_jobs", "async_job_events"),
    stdout = path, stderr = FALSE
  )
  expect_equal(status, 0L)
}

run_restore <- function(env, dump) {
  env$.async_job_run_backup_restore(
    list(job_id = "zz-rst-own"),
    list(backup_dir = dirname(dump), restore_file = dump), NULL, NULL
  )
}

test_that("jobs that only came back with the dump neither block nor start", {
  skip_if(Sys.which("mysqldump") == "" || Sys.which("mysql") == "", "no MySQL client programs")
  env <- local_restore_stack()
  skip_if(
    nrow(env$async_job_repository_find_active_by_type("backup_create")) > 0,
    "another backup job is active in the test database"
  )
  dump <- file.path(withr::local_tempdir(), "dump.sql")

  # While the dump is made: its own job, a safety backup's restore job, waiting,
  # cancelled and retried work, a job of another worker, and a finished one.
  seed_job(env, "writer", "backup_create", "running", claimed = TRUE)
  seed_job(env, "earlier", "backup_restore", "running", claimed = TRUE)
  seed_job(env, "waiting", "omim_update", "queued")
  seed_job(env, "cancelling", "zz_type", "cancel_requested", claimed = TRUE)
  seed_job(env, "retrying", "zz_type", "failed",
    max_attempts = 3L, attempt_count = 1L, next_attempt_at = "2099-01-01 00:00:00"
  )
  seed_job(env, "live", "zz_type", "running", claimed = TRUE)
  seed_job(env, "still_waiting", "zz_type", "queued")
  seed_job(env, "done", "zz_type", "completed")
  dump_job_tables(env, dump)

  # Until the restore everything ended, except the job of the other worker and
  # one that still waits.
  finish(env, c("writer", "earlier", "waiting", "retrying"))
  finish(env, "cancelling", "cancelled")
  seed_job(env, "own", "backup_restore", "running", claimed = TRUE, minutes_ago = 0)

  real_restore <- env$execute_restore
  env$execute_restore <- function(...) {
    result <- real_restore(...)
    expect_equal(job_rows(env)["writer", "status"], "running")
    # Somebody uses the restored database before the clean-up.
    seed_job(env, "new", "omim_update", "queued", minutes_ago = 0)
    result
  }
  result <- run_restore(env, dump)

  expect_equal(result$status, "completed")
  expect_equal(result$post_restore_jobs, "ok")
  after <- job_rows(env)
  stale <- c("writer", "earlier", "waiting", "cancelling", "retrying")
  expect_equal(after[stale, "status"], rep("failed", 5))
  expect_equal(after[stale[1:4], "last_error_code"], rep("RESTORED_FROM_BACKUP", 4))
  expect_true(all(is.na(after[stale, "active_request_hash"])))
  expect_true(all(is.na(after[stale, "claim_token"])))
  expect_equal(after["live", "status"], "running")
  expect_equal(after["live", "claim_token"], "token-live")
  expect_equal(after[c("still_waiting", "new"), "status"], c("queued", "queued"))
  expect_equal(after["done", "status"], "completed")
  expect_true(is.na(after["done", "last_error_code"]))
  for (type in c("backup_create", "backup_restore")) {
    expect_equal(nrow(env$async_job_repository_find_active_by_type(type)), 0L, info = type)
  }
})

test_that("a restore that stops half-way does not block restoring the safety backup", {
  skip_if(Sys.which("mysqldump") == "" || Sys.which("mysql") == "", "no MySQL client programs")
  env <- local_restore_stack()
  dump <- file.path(withr::local_tempdir(), "dump.sql")
  seed_job(env, "writer", "backup_create", "running", claimed = TRUE)
  dump_job_tables(env, dump)
  finish(env, "writer")
  cat("INSERT INTO zz_no_such_table VALUES (1);\n-- Dump completed\n", file = dump, append = TRUE)

  expect_error(run_restore(env, dump), "Restore failed")
  expect_equal(job_rows(env)["writer", "status"], "failed")
})
