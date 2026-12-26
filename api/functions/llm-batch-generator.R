# functions/llm-batch-generator.R
#
# Batch LLM generation orchestrator for cluster summaries.
# Chains after clustering job completion and processes clusters with cache-first lookup.
#
# Key features:
# - Cache-first lookup for each cluster (skips cached summaries)
# - Per-cluster progress reporting
# - Graceful failure (one failed cluster doesn't stop the batch), but the batch
#   gives up when the provider itself is failing
#
# Retries of a failing Gemini call live in llm_chat_structured(), not here.

require(logger)
# Make ellmer optional - LLM features require it but basic API functions don't
if (!requireNamespace("ellmer", quietly = TRUE)) {
  log_warn("ellmer package not available - LLM batch generation disabled")
}

log_threshold(INFO)

# Load LLM service functions (if not already loaded)
if (!exists("generate_cluster_summary", mode = "function")) {
  if (file.exists("functions/llm-service.R")) {
    source("functions/llm-service.R", local = TRUE)
  }
}

# Load cache repository functions (if not already loaded)
if (!exists("get_cached_summary", mode = "function")) {
  if (file.exists("functions/llm-cache-repository.R")) {
    source("functions/llm-cache-repository.R", local = TRUE)
  }
}

# Load the cluster-row -> cluster_data builder (extracted helper) if not present
if (!exists("llm_batch_build_cluster_data", mode = "function")) {
  if (file.exists("functions/llm-batch-cluster-data.R")) {
    source("functions/llm-batch-cluster-data.R", local = TRUE)
  }
}

# Load progress reporter (if not already loaded)
if (!exists("create_progress_reporter", mode = "function")) {
  if (file.exists("functions/job-progress.R")) {
    source("functions/job-progress.R", local = TRUE)
  }
}

# Load LLM judge module (if not already loaded)
if (!exists("generate_and_validate_with_judge", mode = "function")) {
  if (file.exists("functions/llm-judge.R")) {
    source("functions/llm-judge.R", local = TRUE)
  }
}

llm_cluster_progress_message <- function(cluster_num, current, total) {
  sprintf(
    "Cluster %s (%d/%d)",
    as.character(cluster_num[[1]]),
    as.integer(current),
    as.integer(total)
  )
}


#' Decide whether a cluster's cache-first lookup should short-circuit (#488)
#'
#' The batch executor is cache-first: a cluster with a judged summary for its
#' hash normally skips generation. A summary that never got a verdict (the judge
#' was unreachable, or a curator generated it on demand) is not finished, so it
#' is generated and judged again. A forced regeneration always runs.
#'
#' @param cached The `get_cached_summary()` result (NULL / 0-row => cache miss).
#' @param force Logical, TRUE to force regeneration regardless of cache hit.
#' @return TRUE to skip generation (use the cached summary); FALSE to (re)generate.
#' @export
llm_should_skip_cached <- function(cached, force = FALSE) {
  if (isTRUE(force) || !is.data.frame(cached) || nrow(cached) == 0L) {
    return(FALSE)
  }
  if (!identical(as.character(cached[["validation_status"]][1]), "pending")) {
    return(TRUE)
  }

  summary <- tryCatch(
    jsonlite::fromJSON(as.character(cached[["summary_json"]][1])),
    error = function(e) NULL
  )
  verdict <- as.character(summary[["llm_judge_verdict"]] %||% NA_character_)[1]
  reasoning <- as.character(summary[["llm_judge_reasoning"]] %||% "")[1]
  # Older rows recorded an unreachable judge as "low_confidence" with this text.
  judged <- !is.na(verdict) && verdict != "judge_unavailable" &&
    !startsWith(reasoning, "Judge validation failed:")
  judged
}


#' Queue LLM batch generation for a set of clusters
#'
#' A forced and a normal run of the same clusters are different work; two
#' identical requests are not. The parent id therefore stays out of the job
#' identity, and a second request returns the job that is already active.
#'
#' @param clusters Tibble of cluster data from the published snapshot
#' @param cluster_type Character, "functional" or "phenotype"
#' @param parent_job_id Character, id that ties the jobs of one request together
#' @param force Logical, if TRUE regenerate even for clusters already cached
#'   (bypasses the executor's cache-first short-circuit). Default FALSE.
#'
#' @return List with either `skipped = TRUE` and a `reason`, or `job_id`,
#'   `status` and `duplicate` of the queued (or already active) job.
#'
#' @export
trigger_llm_batch_generation <- function(clusters, cluster_type, parent_job_id, force = FALSE) {
  skip <- function(reason) {
    log_warn("[LLM-Batch] Skipping: {reason}")
    list(skipped = TRUE, reason = reason)
  }

  if (!is_gemini_configured()) {
    return(skip("GEMINI_API_KEY environment variable not set"))
  }
  if (is.null(clusters) || !is.data.frame(clusters)) {
    return(skip("Invalid clusters input"))
  }
  if (nrow(clusters) == 0) {
    return(skip("No clusters to process"))
  }

  # The registered durable handler resolves DB creds at run time via
  # async_job_db_connect() (#535 S2b) — no db_config in the payload.
  tryCatch(
    {
      identity <- list(clusters = clusters, cluster_type = cluster_type, force = isTRUE(force))
      submission <- async_job_service_submit(
        job_type = "llm_generation",
        request_payload = c(identity, list(parent_job_id = parent_job_id)),
        hash_payload = identity
      )
      job_id <- submission$job$job_id[[1]]
      log_info(
        "[LLM-Batch] {if (submission$duplicate) 'Already active' else 'Queued'}: ",
        "job {job_id} for {nrow(clusters)} {cluster_type} clusters (parent={parent_job_id})"
      )
      list(
        job_id = job_id,
        status = if (submission$duplicate) as.character(submission$job$status[[1]]) else "accepted",
        duplicate = submission$duplicate
      )
    },
    error = function(e) skip(paste("Job creation failed:", conditionMessage(e)))
  )
}


# Provider errors in a row after which the remaining clusters are not tried.
LLM_BATCH_MAX_PROVIDER_ERRORS <- 3L

# Generations per cluster and run: a summary the judge rejects gets one new try.
LLM_BATCH_MAX_GENERATIONS <- 2L

#' Generate and judge the summary of one cluster row
#'
#' @param cluster_row One-row tibble of the job's clusters.
#' @param cluster_type Character, "functional" or "phenotype".
#' @param cluster_num Cluster label for messages.
#' @param force Logical, ignore an existing summary.
#' @return List with `outcome` ("succeeded", "pending", "rejected", "failed" or
#'   "skipped"), `provider_error`, `permanent` and `error`.
#' @keywords internal
.llm_batch_process_cluster <- function(cluster_row, cluster_type, cluster_num, force) {
  built <- llm_batch_build_cluster_data(cluster_row, cluster_type, cluster_num)
  if (!isTRUE(built$ok)) {
    log_warn("Cluster {cluster_num} cannot be summarised: {built$reason}")
    return(list(outcome = "failed", provider_error = FALSE, permanent = FALSE, error = built$reason))
  }

  if (llm_should_skip_cached(get_cached_summary(built$cluster_hash), force)) {
    log_debug("Cluster {cluster_num} found in cache")
    return(list(outcome = "skipped", provider_error = FALSE, permanent = FALSE, error = NULL))
  }

  for (generation in seq_len(LLM_BATCH_MAX_GENERATIONS)) {
    result <- generate_and_validate_with_judge(
      cluster_data = built$cluster_data,
      cluster_type = cluster_type,
      # The snapshot's hash, which is what the API looks summaries up by.
      cluster_hash = built$cluster_hash
    )
    if (!identical(result$validation_status, "rejected")) {
      break
    }
    log_warn("Cluster {cluster_num} rejected by judge ({generation}/{LLM_BATCH_MAX_GENERATIONS})")
  }

  outcome <- switch(result$validation_status,
    validated = "succeeded",
    pending = "pending",
    rejected = "rejected",
    "failed"
  )
  log_info("Cluster {cluster_num}: {outcome} (cache_id={result$cache_id %||% 'none'})")
  list(
    outcome = outcome,
    provider_error = isTRUE(result$provider_error),
    permanent = isTRUE(result$permanent),
    error = result$error
  )
}


#' LLM batch executor for processing clusters
#'
#' Runs in the durable async worker, on the worker's database pool.
#'
#' @param params List containing:
#'   - clusters: Tibble of cluster data
#'   - cluster_type: Character, "functional" or "phenotype"
#'   - force: Logical, regenerate clusters that already have a summary
#'   - parent_job_id: Character, id that ties the jobs of one request together
#'   - .__job_id__: Character, UUID injected by the durable handler
#'
#' @return List with integer counts:
#'   - total: clusters in the job
#'   - succeeded: summaries accepted by the judge
#'   - pending: summaries stored without the judge's approval (low confidence,
#'     or the judge could not be reached)
#'   - rejected: summaries the judge refused
#'   - failed: clusters without a new summary
#'   - skipped: clusters that already had a judged summary
#'
#' @details
#' Raises an error, so the job is reported as failed, when Gemini refuses the key
#' or model, when it fails for several clusters in a row, or when no cluster got
#' any result. Summaries written before that stay; running the job again without
#' `force` continues with the remaining clusters.
#'
#' @export
llm_batch_executor <- function(params) {
  clusters <- params$clusters
  cluster_type <- params$cluster_type
  job_id <- params$.__job_id__ %||% "unknown"
  force <- isTRUE(params$force)

  if (is.null(clusters) || !is.data.frame(clusters)) {
    stop("LLM batch job has no usable cluster table", call. = FALSE)
  }
  total <- nrow(clusters)
  log_info(
    "[LLM-Executor] Processing {total} {cluster_type} clusters ",
    "(job={job_id}, parent={params$parent_job_id %||% 'unknown'}, force={force})"
  )

  reporter <- create_progress_reporter(job_id)
  counts <- c(succeeded = 0L, pending = 0L, rejected = 0L, failed = 0L, skipped = 0L)
  count_text <- function() {
    sprintf(
      "%d succeeded, %d pending, %d rejected, %d failed, %d cached",
      counts[["succeeded"]], counts[["pending"]], counts[["rejected"]],
      counts[["failed"]], counts[["skipped"]]
    )
  }
  provider_errors <- 0L
  last_error <- NULL

  for (i in seq_len(total)) {
    cluster_row <- clusters[i, ]
    # Both 'cluster' and 'cluster_number' column names occur.
    cluster_num <- cluster_row[["cluster_number"]] %||% cluster_row[["cluster"]] %||% i

    reporter(
      step = "generation",
      message = llm_cluster_progress_message(cluster_num, i, total),
      current = i,
      total = total
    )

    result <- .llm_batch_process_cluster(cluster_row, cluster_type, cluster_num, force)
    counts[[result$outcome]] <- counts[[result$outcome]] + 1L
    last_error <- result$error %||% last_error

    if (result$outcome != "skipped") {
      provider_errors <- if (result$provider_error) provider_errors + 1L else 0L
    }
    if (result$permanent || provider_errors >= LLM_BATCH_MAX_PROVIDER_ERRORS) {
      stop(sprintf(
        "LLM batch stopped at cluster %d of %d because Gemini is not usable: %s (%s)",
        i, total, result$error %||% "unknown error", count_text()
      ), call. = FALSE)
    }

    # Return memory to the OS during long batch runs.
    if (i %% 10 == 0) {
      gc(verbose = FALSE)
    }
  }

  if (total > 0L && counts[["failed"]] == total) {
    stop(sprintf(
      "LLM batch produced no summaries: %s", last_error %||% "unknown error"
    ), call. = FALSE)
  }

  reporter(
    step = "complete",
    message = paste("Done:", count_text()),
    current = total,
    total = total
  )
  log_info("LLM batch generation complete: {count_text()} (total={total})")

  c(list(total = as.integer(total)), as.list(counts))
}
