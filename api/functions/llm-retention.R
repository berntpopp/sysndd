# functions/llm-retention.R
#
# Daily pruning of LLM history: superseded cluster summaries and the generation
# log, which stores the full prompt and answer of every Gemini call. A row that
# is current is never deleted, whatever its age.
#
# Same shape as async-job-retention.R (injected database functions, candidate ids
# read without locks, deletion by primary key with the condition checked again).
#
# Dependencies (sourced before this file): log-cleanup.R, async-job-retention.R

LLM_RETENTION_DEFAULT_DAYS <- 365L

.llm_retention_tables <- list(
  list(table = "llm_cluster_summary_cache", id = "cache_id", where = "is_current = 0 AND "),
  list(table = "llm_generation_log", id = "log_id", where = "")
)

#' Resolve the LLM retention window from the environment
#'
#' @param getenv Function used to read env vars (injectable for tests).
#' @return Integer days from `LLM_RETENTION_DAYS`; fails on an invalid value.
#' @export
llm_retention_days_from_env <- function(getenv = Sys.getenv) {
  validate_retention_days(getenv("LLM_RETENTION_DAYS", ""), LLM_RETENTION_DEFAULT_DAYS)
}

#' Delete old LLM history
#'
#' @param retention_days Integer, rows created earlier than this many days ago
#'   are deleted.
#' @param query_fn Function(sql, params) returning a data frame.
#' @param execute_fn Function(sql, params) returning the number of affected rows.
#' @param dry_run Logical, count only.
#' @param batch_size Integer, rows per statement.
#' @param max_batches Integer, statements per table and run; the rest is left
#'   for the next run.
#' @param logger Function(msg) for progress.
#' @return Invisibly, a named integer vector of rows deleted (or, for a dry run,
#'   counted) per table.
#' @export
run_llm_retention <- function(retention_days, query_fn, execute_fn, dry_run = FALSE,
                              batch_size = 1000L, max_batches = 1000L, logger = message) {
  retention_days <- validate_retention_days(retention_days, LLM_RETENTION_DEFAULT_DAYS)

  prune <- function(target) {
    where <- paste0(target$where, "created_at < DATE_SUB(NOW(), INTERVAL ? DAY)")
    if (dry_run) {
      count <- query_fn(
        sprintf("SELECT COUNT(*) AS n FROM %s WHERE %s", target$table, where),
        list(retention_days)
      )
      return(as.integer(count$n[[1]]))
    }

    deleted <- 0L
    for (batch in seq_len(max_batches)) {
      ids <- query_fn(
        sprintf(
          "SELECT %1$s AS id FROM %2$s WHERE %3$s ORDER BY %1$s LIMIT ?",
          target$id, target$table, where
        ),
        list(retention_days, as.integer(batch_size))
      )$id
      if (length(ids) == 0L) {
        break
      }
      deleted <- deleted + as.integer(execute_fn(
        sprintf(
          "DELETE FROM %s WHERE %s IN (%s) AND %s",
          target$table, target$id, paste(rep("?", length(ids)), collapse = ", "), where
        ),
        c(as.list(ids), list(retention_days))
      ))
      if (length(ids) < batch_size) {
        break
      }
    }
    deleted
  }

  counts <- vapply(.llm_retention_tables, prune, integer(1))
  names(counts) <- vapply(.llm_retention_tables, `[[`, character(1), "table")
  logger(sprintf(
    "[llm-retention] %s %d superseded summaries and %d generation log rows (retention %d days)",
    if (dry_run) "DRY RUN: would delete" else "deleted",
    counts[["llm_cluster_summary_cache"]], counts[["llm_generation_log"]], retention_days
  ))
  invisible(counts)
}
