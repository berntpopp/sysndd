# functions/async-job-repository-lifecycle.R
#
# Lease and cancellation writes for durable async jobs: heartbeat, cancel,
# and stale-lease recovery. (The heartbeat process of a running job has its own
# copies of the renewal and the final cancel write, see async-job-heartbeat.R.) Loaded by async-job-repository.R,
# after async-job-repository-helpers.R, whose primitives it uses.

#' Cancel a job that has not started, or ask a running job to stop
#'
#' A queued job and a failed job that still waits for a retry are cancelled
#' immediately. A running job moves to `cancel_requested`; the heartbeat
#' process of the worker that holds the claim ends it. Finished jobs (including failures without a retry)
#' are left as they are, so cancelling can never rewrite history.
#'
#' @param job_id Character job identifier.
#' @param cancelled_by Optional user_id.
#' @param allow_running Logical; when FALSE a running job is not touched.
#' @param conn Optional connection or pool for dependency injection.
#'
#' @return Integer affected rows; 0 when nothing could be cancelled.
#' @export
async_job_repository_cancel <- function(
  job_id,
  cancelled_by = NULL,
  allow_running = TRUE,
  conn = NULL
) {
  user_id <- as.integer(.async_job_scalar(cancelled_by, NA_integer_))

  # Two guarded updates instead of one CASE per column: MySQL applies SET
  # clauses left to right, and each statement here has one obvious outcome.
  cancelled <- db_execute_statement(
    paste(
      "UPDATE async_jobs",
      "SET status = 'cancelled',",
      "cancelled_by = ?,",
      "completed_at = CURRENT_TIMESTAMP(6),",
      "claimed_by_worker = NULL,",
      "claim_token = NULL,",
      "worker_hostname = NULL,",
      "worker_pid = NULL,",
      "last_heartbeat_at = NULL,",
      "claim_expires_at = NULL,",
      "next_attempt_at = NULL",
      "WHERE job_id = ? AND (status = 'queued' OR",
      "(status = 'failed' AND attempt_count < max_attempts AND next_attempt_at IS NOT NULL))"
    ),
    list(user_id, job_id),
    conn = conn
  )
  if (cancelled > 0L || !isTRUE(allow_running)) {
    return(as.integer(cancelled))
  }

  as.integer(db_execute_statement(
    paste(
      "UPDATE async_jobs",
      "SET status = 'cancel_requested', cancelled_by = ?",
      "WHERE job_id = ? AND status = 'running'"
    ),
    list(user_id, job_id),
    conn = conn
  ))
}

#' Extend the lease for a running job
#'
#' @param job_id Character job identifier.
#' @param lease_seconds Integer lease duration.
#' @param conn Optional connection or pool for dependency injection.
#'
#' @return Integer affected rows.
#' @export
async_job_repository_heartbeat <- function(job_id, lease_seconds, claim_token, conn = NULL) {
  db_execute_statement(
    paste(
      "UPDATE async_jobs",
      "SET last_heartbeat_at = CURRENT_TIMESTAMP(6),",
      "claim_expires_at = DATE_ADD(CURRENT_TIMESTAMP(6), INTERVAL ? SECOND)",
      "WHERE job_id = ? AND claim_token = ? AND status IN ('running', 'cancel_requested')"
    ),
    list(as.integer(lease_seconds), job_id, claim_token),
    conn = conn
  )
}

#' Recover stale leases for jobs whose worker heartbeat expired
#'
#' @param now POSIXct time used for stale detection.
#' @param conn Optional connection or pool for dependency injection.
#'
#' @return Tibble with jobs_recovered count.
#' @export
async_job_repository_recover_stale <- function(now = Sys.time(), conn = NULL) {
  recovered <- db_with_transaction(function(txn_conn) {
    db_execute_statement(
      paste(
        "UPDATE async_jobs",
        "SET completed_at = CASE",
        "  WHEN status = 'cancel_requested' THEN CURRENT_TIMESTAMP(6)",
        "  WHEN attempt_count < max_attempts THEN NULL",
        "  ELSE CURRENT_TIMESTAMP(6)",
        "END,",
        "claimed_by_worker = NULL,",
        "claim_token = NULL,",
        "worker_hostname = NULL,",
        "worker_pid = NULL,",
        "last_heartbeat_at = NULL,",
        "claim_expires_at = NULL,",
        "scheduled_at = CASE",
        "  WHEN status = 'cancel_requested' THEN scheduled_at",
        "  WHEN attempt_count < max_attempts THEN ?",
        "  ELSE scheduled_at",
        "END,",
        "next_attempt_at = NULL,",
        "last_error_code = CASE",
        "  WHEN status = 'cancel_requested' THEN last_error_code",
        "  ELSE 'LEASE_EXPIRED'",
        "END,",
        "last_error_message = CASE",
        "  WHEN status = 'cancel_requested' THEN last_error_message",
        "  ELSE 'Job lease expired before completion'",
        "END,",
        "status = CASE",
        "  WHEN status = 'cancel_requested' THEN 'cancelled'",
        "  WHEN attempt_count < max_attempts THEN 'queued'",
        "  ELSE 'failed'",
        "END",
        "WHERE status IN ('running', 'cancel_requested')",
        "AND claim_expires_at IS NOT NULL",
        "AND claim_expires_at <= ?"
      ),
      list(now, now),
      conn = txn_conn
    )
  }, pool_obj = conn)

  tibble::tibble(jobs_recovered = as.integer(recovered %||% 0L))
}
