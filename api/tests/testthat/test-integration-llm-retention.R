# tests/testthat/test-integration-llm-retention.R
#
# The daily pruning of LLM history against the real tables, rolled back.

library(testthat)

for (file in c("db-helpers", "log-cleanup", "async-job-retention", "llm-retention")) {
  source_api_file(file.path("functions", paste0(file, ".R")), local = FALSE)
}

test_that("only old superseded summaries and old log rows are pruned", {
  skip_if_no_test_db()
  with_test_db_transaction({
    con <- getOption(".test_db_con")
    add_summary <- function(hash, is_current, age_days) {
      DBI::dbExecute(
        con,
        "INSERT INTO llm_cluster_summary_cache
           (cluster_type, cluster_number, cluster_hash, model_name, summary_json, is_current, created_at)
         VALUES ('functional', 1, ?, 'm', '{}', ?, NOW() - INTERVAL ? DAY)",
        params = list(hash, is_current, age_days)
      )
    }
    add_log <- function(hash, age_days) {
      DBI::dbExecute(
        con,
        "INSERT INTO llm_generation_log
           (cluster_type, cluster_number, cluster_hash, model_name, prompt_text, status, created_at)
         VALUES ('functional', 1, ?, 'm', 'p', 'success', NOW() - INTERVAL ? DAY)",
        params = list(hash, age_days)
      )
    }
    add_summary("ret-published", 1L, 900L)
    for (i in 1:3) add_summary("ret-old", 0L, 400L)
    add_summary("ret-recent", 0L, 300L)
    for (i in 1:3) add_log("ret-old", 400L)
    add_log("ret-recent", 300L)

    remaining <- function(table) {
      DBI::dbGetQuery(
        con, paste("SELECT cluster_hash FROM", table, "WHERE cluster_hash LIKE 'ret-%' ORDER BY 1")
      )$cluster_hash
    }
    run <- function(...) {
      suppressMessages(run_llm_retention(
        365L,
        query_fn = function(sql, params) db_execute_query(sql, params, conn = con),
        execute_fn = function(sql, params) db_execute_statement(sql, params, conn = con),
        ...
      ))
    }

    planned <- run(dry_run = TRUE)
    expect_gte(planned[["llm_cluster_summary_cache"]], 3L)
    expect_length(remaining("llm_cluster_summary_cache"), 5L)

    expect_equal(run(batch_size = 2L), planned)
    expect_equal(remaining("llm_cluster_summary_cache"), c("ret-published", "ret-recent"))
    expect_equal(remaining("llm_generation_log"), "ret-recent")
  })
})

test_that("an invalid retention window stops the run instead of deleting everything", {
  expect_equal(llm_retention_days_from_env(function(name, default) ""), 365L)
  expect_error(llm_retention_days_from_env(function(name, default) "0"), "invalid retention days")
})
