# api/functions/async-job-restore-cleanup.R
#
# A restore replaces the async_jobs table with the one from the dump. Every job
# that was active while the dump was made comes back as active: at least the
# backup job that wrote the dump, often the restore job a safety backup belongs
# to, and whatever was queued that day. Nobody works on these jobs any more. Left
# alone they block new backups and restores until their lease ends, and queued
# ones would start long after somebody asked for them.
#
# So the worker notes which jobs are active right before the restore, and
# afterwards ends every active job that is neither in that note nor newer than it.

# One value per job state: the claim token while a worker holds the job, the
# status otherwise. A restored row with another token belongs to a finished claim.
.async_job_restore_key_sql <- "CONCAT(job_id, ':', COALESCE(claim_token, status))"

#' Note the active jobs and the database time right before a restore.
#'
#' @param conn Optional connection or pool.
#' @return List with `taken_at` (database time as text) and `keys`.
#' @export
async_job_restore_snapshot <- function(conn = NULL) {
  # The time first: a job claimed between the two statements counts as newer.
  taken_at <- db_execute_query(
    "SELECT CAST(CURRENT_TIMESTAMP(6) AS CHAR) AS taken_at", conn = conn
  )$taken_at
  keys <- db_execute_query(
    paste(
      "SELECT", .async_job_restore_key_sql, "AS job_key FROM async_jobs WHERE",
      .async_job_active_status_sql
    ),
    conn = conn
  )$job_key
  list(taken_at = as.character(taken_at), keys = as.character(keys))
}

#' End the active jobs that only came back with a restored dump.
#'
#' Safe to run when the restore failed half-way or never reached async_jobs:
#' then the rows are the ones from the snapshot, or newer.
#'
#' @param snapshot List from `async_job_restore_snapshot()`.
#' @param conn Optional connection or pool.
#' @return Integer number of jobs marked as failed.
#' @export
async_job_fail_restored_jobs <- function(snapshot, conn = NULL) {
  keep <- if (length(snapshot$keys) > 0) {
    sprintf(
      "AND %s NOT IN (%s)", .async_job_restore_key_sql,
      paste(rep("?", length(snapshot$keys)), collapse = ", ")
    )
  }
  as.integer(db_execute_statement(
    paste(
      "UPDATE async_jobs",
      # `status` last: MySQL evaluates assignments from left to right.
      "SET completed_at = CURRENT_TIMESTAMP(6), claimed_by_worker = NULL,",
      "claim_token = NULL, worker_hostname = NULL, worker_pid = NULL,",
      "last_heartbeat_at = NULL, claim_expires_at = NULL, next_attempt_at = NULL,",
      "last_error_code = 'RESTORED_FROM_BACKUP',",
      "last_error_message = 'This job was active when the restored backup was made.",
      "Start it again if it is still needed.',",
      "status = 'failed'",
      "WHERE", .async_job_active_status_sql,
      "AND submitted_at < ? AND COALESCE(started_at, submitted_at) < ?",
      keep
    ),
    c(list(snapshot$taken_at, snapshot$taken_at), as.list(snapshot$keys)),
    conn = conn
  ))
}
