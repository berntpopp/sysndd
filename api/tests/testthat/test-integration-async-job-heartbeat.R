# tests/testthat/test-integration-async-job-heartbeat.R
#
# The lease of a running job, proven with real worker processes on MySQL and a
# lease that is much shorter than the job. See async-job-heartbeat-fixtures.R.

library(testthat)
library(withr)

source(
  file.path(get_api_dir(), "tests", "testthat", "async-job-heartbeat-fixtures.R"),
  local = TRUE
)

skip_unless_workers_can_run <- function() {
  skip_if_no_test_db()
  skip_on_os(c("windows", "mac"))
  for (package in c("callr", "processx", "ps", "pool", "uuid")) skip_if_not_installed(package)
  con <- get_test_db_connection()
  on.exit(DBI::dbDisconnect(con))
  skip_if_not(DBI::dbExistsTable(con, "async_jobs"), "async_jobs table missing")
}

test_that("a job that outlives its lease without progress reports runs once", {
  skip_unless_workers_can_run()
  fixture <- heartbeat_fixture(lease = 6L)
  job_id <- fixture$submit("heartbeat_busy", seconds = 16)

  fixture$start_worker()
  expect_true(heartbeat_await(function() length(fixture$journal("started")) == 1L), info = fixture$log())
  fixture$start_worker() # recovers stale leases and claims whatever is free

  expect_true(
    heartbeat_await(function() fixture$job(job_id)$status == "completed"),
    info = fixture$log()
  )
  job <- fixture$job(job_id)
  expect_equal(length(fixture$journal("started")), 1L)
  expect_equal(length(fixture$journal("finished")), 1L)
  expect_equal(as.integer(job$attempt_count), 1L)
  expect_true(is.na(job$last_error_code))
})

test_that("a killed worker takes its heartbeat process and connections with it", {
  skip_unless_workers_can_run()
  fixture <- heartbeat_fixture(lease = 6L)
  connections_before <- fixture$connections()
  job_id <- fixture$submit("heartbeat_busy", seconds = 60)
  fixture$start_worker()

  expect_true(heartbeat_await(function() length(fixture$journal("started")) == 1L), info = fixture$log())
  worker_pid <- fixture$journal("started")
  expect_true(heartbeat_await(function() length(heartbeat_children(worker_pid)) == 1L))
  heartbeat_pid <- heartbeat_children(worker_pid)
  first_expiry <- fixture$job(job_id)$claim_expires_at
  expect_true(heartbeat_await(function() fixture$job(job_id)$claim_expires_at > first_expiry))

  tools::pskill(worker_pid, tools::SIGKILL)

  expect_true(heartbeat_await(function() !heartbeat_process_alive(heartbeat_pid), timeout = 15))
  expect_true(heartbeat_await(function() fixture$connections() == connections_before, timeout = 15))

  # Nobody renews the lease any more, so another worker takes the job over.
  fixture$start_worker()
  expect_true(heartbeat_await(function() length(fixture$journal("started")) == 2L), info = fixture$log())
  expect_equal(as.integer(fixture$job(job_id)$attempt_count), 2L)
})

test_that("losing the claim stops the handler's writes and rolls back its transaction", {
  skip_unless_workers_can_run()
  fixture <- heartbeat_fixture(lease = 6L)
  connections_before <- fixture$connections()
  job_id <- fixture$submit("heartbeat_writer", seconds = 60)
  worker <- fixture$start_worker()
  expect_true(
    heartbeat_await(function() fixture$events(job_id, "test_write") > 3L),
    info = fixture$log()
  )

  # Another owner takes the row, as stale recovery plus a second claim would.
  DBI::dbExecute(
    fixture$con,
    "UPDATE async_jobs SET claim_token = 'other-owner', claim_expires_at = CURRENT_TIMESTAMP(6) + INTERVAL 1 HOUR
     WHERE job_id = ?",
    params = list(job_id)
  )

  expect_true(heartbeat_await(function() !worker$is_alive(), timeout = 30), info = fixture$log())
  writes <- fixture$events(job_id, "test_write")
  Sys.sleep(1)
  expect_equal(fixture$events(job_id, "test_write"), writes)
  expect_equal(fixture$uncommitted_rows(job_id), 0L)
  expect_equal(length(fixture$journal("finished")), 0L)
  # The new owner's row is untouched.
  job <- fixture$job(job_id)
  expect_equal(job$status, "running")
  expect_equal(job$claim_token, "other-owner")
  expect_equal(fixture$events(job_id, "interrupted"), 1L)
  expect_true(heartbeat_await(function() fixture$connections() == connections_before, timeout = 15))
})

test_that("a running job that may be interrupted can be cancelled", {
  skip_unless_workers_can_run()
  fixture <- heartbeat_fixture(lease = 6L)
  job_id <- fixture$submit("heartbeat_writer", seconds = 60)
  worker <- fixture$start_worker()
  expect_true(
    heartbeat_await(function() fixture$events(job_id, "test_write") > 0L),
    info = fixture$log()
  )

  DBI::dbExecute(
    fixture$con, "UPDATE async_jobs SET status = 'cancel_requested' WHERE job_id = ?",
    params = list(job_id)
  )

  expect_true(heartbeat_await(function() fixture$job(job_id)$status == "cancelled"), info = fixture$log())
  expect_true(heartbeat_await(function() !worker$is_alive(), timeout = 15))
  expect_equal(fixture$uncommitted_rows(job_id), 0L)
  expect_equal(length(fixture$journal("finished")), 0L)
  expect_true(is.na(fixture$job(job_id)$claim_token))
  expect_equal(fixture$events(job_id, "cancelled"), 1L)
})
