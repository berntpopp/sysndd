# functions/job-progress.R
#
# Progress reporter for code that runs both inside a durable worker job and
# directly in the API process (HGNC, OMIM, PubTator, comparisons, ...).

if (!exists("create_async_job_progress_reporter", mode = "function")) {
  for (progress_path in c("functions/async-job-progress.R", "/app/functions/async-job-progress.R")) {
    if (file.exists(progress_path)) {
      source(progress_path, local = FALSE)
      break
    }
  }
}

#' Create a progress reporter for an async job
#'
#' Writes to the durable job row while a worker claim is active. Outside a
#' claimed job there is no row to update, so the reporter does nothing.
#'
#' @param job_id Character UUID of the job
#' @param throttle_seconds Minimum seconds between writes (default: 2)
#'
#' @return A function(step, message, current = NULL, total = NULL)
#' @export
create_progress_reporter <- function(job_id, throttle_seconds = 2) {
  if (isTRUE(async_job_worker_has_claim_context())) {
    return(create_async_job_progress_reporter(
      job_id = job_id,
      throttle_seconds = throttle_seconds
    ))
  }

  function(step, message, current = NULL, total = NULL) invisible(NULL)
}
