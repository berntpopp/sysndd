# functions/async-job-progress.R
#
# Claim context and progress reporting for the job this worker process is
# running. The scalar and lease helpers here are shared with
# async-job-worker.R and async-job-heartbeat.R.

# Read one field of a claimed job row; NULL when it is absent.
.async_job_claim_field <- function(claimed_job, field) {
  value <- claimed_job[[field]]
  if (is.null(value) || length(value) == 0) {
    return(NULL)
  }

  value[[1]]
}

# Lease used while a handler runs: the run lease, but never shorter than the
# claim lease. Falls back to 60 seconds when neither is a positive integer.
.async_job_run_lease_seconds <- function(worker_config) {
  positive_int <- function(value, default) {
    value <- suppressWarnings(as.integer(value))
    if (length(value) != 1L || is.na(value) || value < 1L) default else value
  }

  claim_lease <- positive_int(worker_config$lease_seconds, 60L)
  max(claim_lease, positive_int(worker_config$job_run_lease_seconds, claim_lease))
}

async_job_worker_set_claim_context <- function(claimed_job, worker_config = NULL) {
  context <- list(
    job_id = .async_job_claim_field(claimed_job, "job_id"),
    claim_token = .async_job_claim_field(claimed_job, "claim_token"),
    worker_config = worker_config
  )

  options(async_job_worker_claim_context = context)
  invisible(context)
}

async_job_worker_get_claim_context <- function() {
  getOption("async_job_worker_claim_context", NULL)
}

async_job_worker_has_claim_context <- function() {
  context <- async_job_worker_get_claim_context()
  !is.null(context) &&
    !is.null(context$claim_token) &&
    nzchar(as.character(context$claim_token))
}

async_job_worker_clear_claim_context <- function() {
  options(async_job_worker_claim_context = NULL)
  invisible(NULL)
}

#' Create a durable progress reporter for a claimed async job
#'
#' Progress is information for a person watching the job. A failed write is
#' logged and otherwise ignored: a short database hiccup must not discard hours
#' of work, and the claim itself is guarded by the heartbeat process and by the
#' fenced completion write.
#'
#' @param job_id Character async job identifier.
#' @param throttle_seconds Numeric minimum interval between within-step writes.
#'
#' @return Function(step, message, current = NULL, total = NULL).
#' @export
create_async_job_progress_reporter <- function(job_id, throttle_seconds = 2) {
  last_write_time <- 0
  last_step <- ""

  function(step, message, current = NULL, total = NULL) {
    if (!async_job_worker_has_claim_context()) {
      return(invisible(NULL))
    }
    context <- async_job_worker_get_claim_context()

    now <- as.numeric(Sys.time())
    is_step_change <- !identical(step, last_step)
    is_complete <- !is.null(current) && !is.null(total) && total > 0 && current >= total

    if (!is_step_change && !is_complete && (now - last_write_time) < throttle_seconds) {
      return(invisible(NULL))
    }

    last_write_time <<- now
    last_step <<- step

    progress_pct <- NULL
    if (!is.null(current) && !is.null(total) && total > 0) {
      progress_pct <- round((as.numeric(current) / as.numeric(total)) * 100, 2)
    }

    tryCatch(
      {
        async_job_repository_update_progress(
          job_id = job_id,
          progress_pct = progress_pct,
          progress_message = message,
          claim_token = context$claim_token
        )
        async_job_repository_heartbeat(
          job_id = job_id,
          lease_seconds = .async_job_run_lease_seconds(as.list(context$worker_config)),
          claim_token = context$claim_token
        )
      },
      error = function(e) {
        # base::message: the argument of this closure masks the function name.
        base::message(sprintf(
          "[async-job] progress write failed job_id=%s step=%s error=%s",
          job_id, step, conditionMessage(e)
        ))
      }
    )

    invisible(NULL)
  }
}
