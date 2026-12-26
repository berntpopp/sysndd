# functions/async-job-heartbeat.R
#
# Keeps the lease of a running job alive while the handler has the worker's
# single R process to itself.
#
# A handler can spend an hour inside one clustering, download or database call
# without reporting progress. If only the handler renewed the lease, that job
# would look abandoned, be re-queued, and run a second time next to the first
# copy. So each job gets a small child process with its own database connection:
#
#   - it renews the lease every few seconds, fenced by the claim token;
#   - when the claim is gone, or could not be renewed for a whole lease, it ends
#     the worker process, so the handler stops writing;
#   - it does the same when a person cancels a job that may be interrupted, and
#     then records the cancellation;
#   - it exits by itself when the worker asks it to (stop file) or is gone.
#
# The worker never kills it: a kill that lands between suspending the worker and
# killing it would leave the worker suspended for good.
#
# Ending the process, not interrupting R: a worker started in the background of
# a shell script ignores SIGINT, and compiled code may not check for it. MySQL
# rolls back whatever the handler had open when the connections close, exactly
# as after a crash, and the container restart policy brings up a fresh worker.

# Program of the child process. callr ships it to a fresh R session, so it must
# not use anything defined outside its own body.
.async_job_heartbeat_child <- function(config) {
  con <- NULL
  disconnect <- function() {
    if (!is.null(con)) try(DBI::dbDisconnect(con), silent = TRUE)
    con <<- NULL
  }
  on.exit(disconnect(), add = TRUE)

  run_sql <- function(params, ...) {
    if (is.null(con)) {
      con <<- do.call(DBI::dbConnect, c(list(RMariaDB::MariaDB()), config$db))
      # Never let a lock held by the worker's own transaction stall renewals.
      DBI::dbExecute(con, "SET SESSION innodb_lock_wait_timeout = 5, lock_wait_timeout = 5")
    }
    DBI::dbExecute(con, paste(...), params = params)
  }

  stop_requested <- function() file.exists(config$stop_file)

  worker_alive <- function() {
    identical(as.integer(ps::ps_ppid(ps::ps_handle())), as.integer(config$worker_pid))
  }

  # One renewal: "renewed", "claim_lost" or "cancelled"; an error on DB trouble.
  renew <- function() {
    renewed <- run_sql(
      list(config$lease_seconds, config$job_id, config$claim_token),
      "UPDATE async_jobs SET last_heartbeat_at = CURRENT_TIMESTAMP(6),",
      "claim_expires_at = DATE_ADD(CURRENT_TIMESTAMP(6), INTERVAL ? SECOND)",
      "WHERE job_id = ? AND claim_token = ? AND status IN ('running', 'cancel_requested')"
    )
    if (renewed < 1) {
      return("claim_lost")
    }
    if (!isTRUE(config$stop_on_cancel)) {
      return("renewed")
    }
    status <- DBI::dbGetQuery(
      con, "SELECT status FROM async_jobs WHERE job_id = ?",
      params = list(config$job_id)
    )$status
    if (identical(as.character(status), "cancel_requested")) "cancelled" else "renewed"
  }

  # After a lost claim the job row belongs to someone else: it gets an entry in
  # its event list, but no other write.
  record_end <- function(reason) {
    tryCatch(
      {
        if (reason == "cancelled") {
          run_sql(
            list(config$job_id, config$claim_token),
            "UPDATE async_jobs SET status = 'cancelled', completed_at = CURRENT_TIMESTAMP(6),",
            "claimed_by_worker = NULL, claim_token = NULL, worker_hostname = NULL,",
            "worker_pid = NULL, last_heartbeat_at = NULL, claim_expires_at = NULL,",
            "next_attempt_at = NULL",
            "WHERE job_id = ? AND claim_token = ? AND status = 'cancel_requested'"
          )
        }
        run_sql(
          list(
            config$job_id, if (reason == "cancelled") "cancelled" else "interrupted",
            paste0("Worker stopped the job (", reason, ")")
          ),
          "INSERT INTO async_job_events (job_id, event_type, event_message) VALUES (?, ?, ?)"
        )
        TRUE
      },
      error = function(e) {
        disconnect()
        FALSE
      }
    )
  }

  # End the worker with everything it started, except this process.
  end_worker <- function(reason) {
    message("[async-job] stopping worker job_id=", config$job_id, " reason=", reason)
    worker <- ps::ps_handle(as.integer(config$worker_pid))
    # Frozen first, so nothing is written from here on. In a container this
    # process disappears together with the worker, so the outcome has to be
    # recorded before the worker is killed.
    try(ps::ps_suspend(worker), silent = TRUE)
    started <- Filter(
      function(process) ps::ps_pid(process) != Sys.getpid(),
      ps::ps_children(worker, recursive = TRUE)
    )
    for (process in started) try(ps::ps_suspend(process), silent = TRUE)
    recorded <- record_end(reason)
    for (process in c(list(worker), started)) try(ps::ps_kill(process), silent = TRUE)
    while (worker_alive()) Sys.sleep(0.05)
    unlink(config$worker_tempdir, recursive = TRUE)
    # The worker may have held a lock on the row. Should this fail as well, the
    # lease expires and stale recovery finishes the job.
    if (!recorded) record_end(reason)
  }

  last_renewal <- Sys.time()
  next_renewal <- last_renewal
  while (worker_alive() && !stop_requested()) {
    if (Sys.time() >= next_renewal) {
      outcome <- tryCatch(renew(), error = function(e) {
        message("[async-job] heartbeat failed job_id=", config$job_id, " error=", conditionMessage(e))
        disconnect()
        "failed"
      })
      # The handler finished while the database answered: the worker is storing
      # the result or already runs its next job.
      if (stop_requested()) {
        break
      }
      now <- Sys.time()
      if (outcome == "renewed") {
        last_renewal <- now
      } else if (outcome == "failed" &&
                   as.numeric(difftime(now, last_renewal, units = "secs")) >= config$lease_seconds) {
        outcome <- "lease_expired"
      }

      if (outcome == "cancelled" || (outcome %in% c("claim_lost", "lease_expired") && config$stop_on_claim_loss)) {
        end_worker(outcome)
        break
      }
      if (outcome == "claim_lost") {
        break
      }
      next_renewal <- now + if (outcome == "renewed") config$interval_seconds else min(2, config$interval_seconds)
    }
    Sys.sleep(0.1)
  }
  invisible(NULL)
}

#' Start the heartbeat process for one claimed job
#'
#' @param job_id,claim_token Identity of the claim to keep alive.
#' @param lease_seconds Lease length written with every renewal.
#' @param stop_on_cancel Logical; end the worker when the job is cancelled.
#' @param stop_on_claim_loss Logical; end the worker when the claim is lost.
#' @param db_config Connection settings; defaults to the worker's runtime config.
#' @param interval_seconds Time between renewals.
#'
#' @return List with the child's `pid` and a `stop()` function, which returns the
#'   child's exit status (0), or NULL when the process could not be started. The job then runs with the renewals of its
#'   progress reports only.
#' @export
async_job_heartbeat_start <- function(
  job_id,
  claim_token,
  lease_seconds,
  stop_on_cancel = FALSE,
  stop_on_claim_loss = TRUE,
  db_config = NULL,
  interval_seconds = max(0.5, min(15, lease_seconds / 4))
) {
  tryCatch(
    {
      db <- async_job_worker_db_config(runtime_config = db_config)
      stop_file <- tempfile("async-job-heartbeat-stop-")
      # callr hands the arguments over in a file inside this session's private
      # temporary directory, so the password never shows up in a process list.
      process <- callr::r_bg(
        .async_job_heartbeat_child,
        args = list(config = list(
          db = db,
          job_id = as.character(job_id),
          claim_token = as.character(claim_token),
          lease_seconds = as.integer(lease_seconds),
          interval_seconds = interval_seconds,
          stop_on_cancel = isTRUE(stop_on_cancel),
          stop_on_claim_loss = isTRUE(stop_on_claim_loss),
          worker_pid = Sys.getpid(),
          worker_tempdir = tempdir(),
          stop_file = stop_file
        )),
        libpath = .libPaths(),
        stdout = NULL,
        stderr = "",
        user_profile = FALSE,
        system_profile = FALSE,
        poll_connection = FALSE,
        cleanup = FALSE
      )
      list(
        pid = process$get_pid(),
        # Waits for the child, so once a handler has finished nothing can end the
        # worker while it stores the result or runs the next job. A child that
        # hangs in a database call is left behind: it sees the stop file before it
        # does anything else.
        stop = function() {
          if (!file.create(stop_file)) {
            process$kill() # disk full: the child cannot be asked
          }
          give_up <- Sys.time() + 10
          while (process$is_alive()) {
            if (Sys.time() >= give_up) {
              return(invisible(NA_integer_))
            }
            Sys.sleep(0.05)
          }
          unlink(stop_file)
          invisible(process$get_exit_status())
        }
      )
    },
    error = function(e) {
      message(sprintf(
        "[async-job] no heartbeat process for job_id=%s: %s", job_id, conditionMessage(e)
      ))
      NULL
    }
  )
}
