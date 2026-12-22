# Test file: test-llm-batch.R
#
# The LLM batch executor with the real client, judge and cache code. Only the
# HTTP answers of Gemini are replaced (httr2 mocks underneath ellmer).
#
# Rollback is not possible: the cache repository opens its own transactions on the
# global pool. Every test uses its own cluster hashes and removes their rows.

library(testthat)
library(withr)

gemini_answer <- function(value, tokens_input = 100L, tokens_output = 20L) {
  httr2::response_json(body = list(
    candidates = list(list(
      content = list(
        role = "model",
        parts = list(list(text = as.character(jsonlite::toJSON(value, auto_unbox = TRUE))))
      ),
      finishReason = "STOP"
    )),
    usageMetadata = list(
      promptTokenCount = tokens_input,
      candidatesTokenCount = tokens_output,
      totalTokenCount = tokens_input + tokens_output
    )
  ))
}

gemini_error <- function(status) {
  httr2::response_json(status_code = status, body = list(error = list(message = "refused")))
}

summary_answer <- function(text = "Generated summary") {
  gemini_answer(list(
    summary = text, key_themes = list("Theme"), pathways = list("Example pathway"),
    tags = list("tag"), confidence = "high"
  ))
}

judge_answer <- function(verdict = "accept") {
  gemini_answer(list(
    is_factually_accurate = TRUE, is_grounded = TRUE, pathways_valid = TRUE,
    confidence_appropriate = TRUE, reasoning = paste("Reasoning for", verdict), verdict = verdict,
    corrections_needed = FALSE
  ), tokens_input = 50L, tokens_output = 5L)
}

#' The batch executor on the test database.
#'
#' @param generation,judge Functions returning the HTTP response of one call.
llm_batch_env <- function(generation = summary_answer, judge = judge_answer, envir = parent.frame()) {
  for (package in c("ellmer", "httr2", "pool")) skip_if_not_installed(package)
  skip_if_no_test_db()
  con <- get_test_db_connection()
  if (!DBI::dbExistsTable(con, "llm_cluster_summary_cache")) {
    DBI::dbDisconnect(con)
    skip("llm_cluster_summary_cache table missing")
  }

  config <- get_test_config()[c("dbname", "host", "user", "password", "port")]
  had_pool <- exists("pool", envir = .GlobalEnv, inherits = FALSE)
  old_pool <- if (had_pool) base::get("pool", envir = .GlobalEnv)
  test_pool <- do.call(pool::dbPool, c(list(RMariaDB::MariaDB(), minSize = 1, maxSize = 2), config))
  assign("pool", test_pool, envir = .GlobalEnv)

  env <- new.env(parent = globalenv())
  for (file in c(
    "db-helpers", "external-proxy-functions", "syndromicity-registry", "llm-summary-config",
    "llm-cache-repository", "llm-settings-repository", "llm-model-config", "llm-client",
    "llm-rate-limiter", "llm-types", "llm-judge-prompts", "llm-prompt-examples", "llm-judge",
    "llm-batch-cluster-data", "llm-batch-generator", "llm-cache-admin-repository"
  )) {
    source_api_file(file.path("functions", paste0(file, ".R")), local = FALSE, envir = env)
  }
  env$create_progress_reporter <- function(...) function(...) invisible(NULL)
  env$GEMINI_RATE_LIMIT$backoff_base <- 0
  env$runif <- function(...) 0

  prefix <- paste0("batch-", substr(uuid::UUIDgenerate(), 1, 8), "-")
  env$calls <- character()
  mock <- function(req) {
    is_judge <- grepl("STRICT scientific", jsonlite::toJSON(req$body$data, auto_unbox = TRUE, force = TRUE), fixed = TRUE)
    env$calls <- c(env$calls, if (is_judge) "judge" else "generation")
    if (is_judge) judge() else generation()
  }
  withr::local_options(httr2_mock = mock, .local_envir = envir)
  withr::local_envvar(
    GEMINI_API_KEY = "test-key", GEMINI_MODEL = NA, EXTERNAL_PROXY_GEMINI_MAX_TRIES = NA,
    .local_envir = envir
  )

  env$run <- function(clusters = 1L, force = FALSE) {
    env$calls <- character()
    rows <- tibble::tibble(
      cluster = seq_len(clusters),
      hash_filter = paste0(prefix, seq_len(clusters)),
      identifiers = rep(list(tibble::tibble(hgnc_id = "HGNC:1", symbol = "GENE1")), clusters),
      term_enrichment = rep(list(tibble::tibble(
        category = "KEGG", term = "t", description = "Example pathway",
        number_of_genes = 1L, fdr = 1e-60
      )), clusters)
    )
    env$llm_batch_executor(list(clusters = rows, cluster_type = "functional", force = force))
  }
  env$published <- function(cluster = 1L) {
    row <- env$get_cached_summary(paste0(prefix, cluster), require_validated = TRUE)
    if (is.null(row)) NULL else jsonlite::fromJSON(row$summary_json[[1]])$summary
  }
  env$rows <- function() {
    DBI::dbGetQuery(
      con, "SELECT * FROM llm_cluster_summary_cache WHERE cluster_hash LIKE ? ORDER BY cache_id",
      params = list(paste0(prefix, "%"))
    )
  }
  env$log_rows <- function() {
    DBI::dbGetQuery(
      con, "SELECT * FROM llm_generation_log WHERE cluster_hash LIKE ? ORDER BY log_id",
      params = list(paste0(prefix, "%"))
    )
  }

  withr::defer(
    {
      for (table in c("llm_cluster_summary_cache", "llm_generation_log")) {
        DBI::dbExecute(
          con, paste("DELETE FROM", table, "WHERE cluster_hash LIKE ?"),
          params = list(paste0(prefix, "%"))
        )
      }
      DBI::dbDisconnect(con)
      pool::poolClose(test_pool)
      if (had_pool) assign("pool", old_pool, envir = .GlobalEnv) else rm("pool", envir = .GlobalEnv)
    },
    envir = envir
  )
  env
}

test_that("a batch publishes judged summaries, and a second run has nothing to do", {
  env <- llm_batch_env()

  result <- env$run(clusters = 2L)

  expect_equal(
    result,
    list(total = 2L, succeeded = 2L, pending = 0L, rejected = 0L, failed = 0L, skipped = 0L)
  )
  expect_equal(env$calls, c("generation", "judge", "generation", "judge"))
  expect_equal(env$published(1L), "Generated summary")

  # Tokens of both calls are recorded, so the cost estimate covers the judge.
  log <- env$log_rows()
  expect_equal(as.integer(sum(log$tokens_input)), 300L)
  expect_equal(as.integer(sum(log$tokens_output)), 50L)

  expect_equal(env$run(clusters = 2L)$skipped, 2L)
  expect_length(env$calls, 0L)
})

test_that("a judge outage keeps the published summary and is repaired by the next run", {
  text <- "First"
  outage <- FALSE
  env <- llm_batch_env(
    generation = function() summary_answer(text),
    judge = function() if (outage) gemini_error(400) else judge_answer()
  )
  env$run()

  outage <- TRUE
  text <- "Second"
  result <- env$run(force = TRUE)
  expect_equal(result$pending, 1L)
  expect_equal(env$published(), "First")

  # A cluster that never had a published summary is not finished either.
  env$run(clusters = 2L)
  expect_null(env$published(2L))
  expect_equal(env$rows()$validation_status[env$rows()$is_current == 1], c("validated", "pending"))

  outage <- FALSE
  text <- "Third"
  repaired <- env$run(clusters = 2L)
  expect_equal(repaired$succeeded, 1L)
  expect_equal(repaired$skipped, 1L)
  expect_equal(env$published(2L), "Third")
})

test_that("a rejected regeneration keeps the published summary and stops after one more try", {
  verdict <- "accept"
  env <- llm_batch_env(judge = function() judge_answer(verdict))
  env$run()

  verdict <- "reject"
  result <- env$run(force = TRUE)

  expect_equal(result$rejected, 1L)
  expect_equal(env$calls, c("generation", "judge", "generation", "judge"))
  expect_equal(env$published(), "Generated summary")
})

test_that("a summary of another cluster with the same number stays published", {
  text <- "First"
  env <- llm_batch_env(generation = function() summary_answer(text))
  env$run(clusters = 2L)

  text <- "Second"
  env$run(clusters = 1L, force = TRUE)
  expect_equal(env$published(1L), "Second")

  # Cluster numbers are positions in one clustering; another clustering (a
  # category selection, a new snapshot) uses them for different clusters.
  other_hash <- sub("1$", "other", env$rows()$cluster_hash[[1]])
  env$save_summary_to_cache(
    "functional", 1L, other_hash, "m",
    summary_json = list(summary = "Other"), validation_status = "validated"
  )
  expect_equal(env$published(1L), "Second")
  expect_equal(env$published(2L), "First")
  expect_equal(env$published("other"), "Other")
})

test_that("a refused key stops the batch after one call and fails the job", {
  env <- llm_batch_env(generation = function() gemini_error(401))

  expect_error(env$run(clusters = 5L), "cluster 1 of 5 because Gemini is not usable")
  expect_equal(env$calls, "generation")
  expect_equal(env$log_rows()$status, "api_error")
})

test_that("a provider outage makes three calls per cluster and gives up after three clusters", {
  env <- llm_batch_env(generation = function() gemini_error(503))

  expect_error(env$run(clusters = 10L), "cluster 3 of 10 because Gemini is not usable")
  expect_length(env$calls, 9L)
  expect_equal(nrow(env$rows()), 0L)
})

test_that("a short outage is retried without losing the cluster", {
  count <- 0L
  env <- llm_batch_env(generation = function() {
    count <<- count + 1L
    if (count == 1L) gemini_error(429) else summary_answer()
  })

  expect_equal(env$run()$succeeded, 1L)
  expect_equal(env$calls, c("generation", "generation", "judge"))
})

test_that("a job without any usable cluster fails", {
  env <- llm_batch_env()
  rows <- tibble::tibble(cluster = 1L, hash_filter = "x", identifiers = list(tibble::tibble(a = 1)))
  expect_error(
    env$llm_batch_executor(list(clusters = rows, cluster_type = "functional")),
    "produced no summaries: missing symbol/hgnc_id columns"
  )
  expect_error(env$llm_batch_executor(list(clusters = NULL)), "no usable cluster table")
})

test_that("nothing is queued without a Gemini key", {
  env <- llm_batch_env()
  withr::local_envvar(GEMINI_API_KEY = NA)
  env$async_job_service_submit <- function(...) stop("must not submit")

  result <- env$trigger_llm_batch_generation(tibble::tibble(cluster = 1L), "functional", "parent")

  expect_true(result$skipped)
  expect_match(result$reason, "GEMINI_API_KEY")
})

test_that("numbers in a stored summary keep their precision", {
  env <- llm_batch_env()
  env$run()
  row <- env$rows()
  env$save_summary_to_cache(
    "functional", 1L, row$cluster_hash[[1]], "m",
    summary_json = list(summary = "s", score = 0.123456789), validation_status = "validated"
  )
  stored <- jsonlite::fromJSON(env$get_cached_summary(row$cluster_hash[[1]])$summary_json)
  expect_equal(stored$score, 0.123456789, tolerance = 1e-12)
})

test_that("a manual decision is stored, repeatable, and refused for an unknown entry", {
  env <- llm_batch_env(judge = function() judge_answer("low_confidence"))
  env$run()
  cache_id <- env$rows()$cache_id[[1]]
  expect_null(env$published())

  expect_equal(env$update_validation_status(cache_id, "validated", validated_by = 3L), "updated")
  expect_equal(env$update_validation_status(cache_id, "validated", validated_by = 3L), "updated")
  expect_equal(env$rows()$validated_by[[1]], 3)
  expect_equal(env$published(), "Generated summary")

  expect_equal(env$update_validation_status(-1L, "validated"), "not_found")
  expect_equal(env$update_validation_status(cache_id, "published"), "invalid_status")
})

test_that("an administrator can review a regenerated summary and publish it", {
  text <- "First"
  verdict <- "accept"
  env <- llm_batch_env(
    generation = function() summary_answer(text), judge = function() judge_answer(verdict)
  )
  env$run()
  statistics_before <- env$get_cache_statistics()
  text <- "Second"
  verdict <- "low_confidence"
  env$run(force = TRUE)
  text <- "Third"
  env$run(force = TRUE)
  ids <- env$rows()$cache_id

  # The published row and both newer proposals are listed and counted.
  own_rows <- function() {
    data <- env$get_cached_summaries_paginated(per_page = 500L)$data
    data[data$cache_id %in% ids, ]
  }
  listed <- own_rows()
  expect_setequal(listed$cache_id, ids)
  expect_equal(listed$is_current[match(ids, listed$cache_id)], c(1, 0, 0))
  statistics <- env$get_cache_statistics()
  expect_equal(
    as.integer(statistics$by_status$pending - statistics_before$by_status$pending), 2L
  )
  expect_equal(
    as.integer(statistics$by_type$functional$count - statistics_before$by_type$functional$count), 2L
  )
  expect_equal(env$published(), "First")

  # Publishing one retires what it replaces, and nothing older can come back.
  expect_equal(env$update_validation_status(ids[[3]], "validated", validated_by = 3L), "updated")
  expect_equal(env$published(), "Third")
  expect_equal(env$rows()$is_current, c(0, 0, 1))
  expect_equal(own_rows()$cache_id, ids[[3]])
  expect_equal(env$update_validation_status(ids[[1]], "validated"), "superseded")
  expect_equal(env$update_validation_status(ids[[2]], "validated"), "superseded")
  expect_equal(env$update_validation_status(ids[[2]], "rejected"), "superseded")
  expect_equal(env$published(), "Third")
})

test_that("rejecting a regenerated summary leaves the published one alone", {
  verdict <- "accept"
  env <- llm_batch_env(judge = function() judge_answer(verdict))
  env$run()
  verdict <- "low_confidence"
  env$run(force = TRUE)
  ids <- env$rows()$cache_id

  expect_equal(env$update_validation_status(ids[[2]], "rejected"), "updated")
  expect_equal(env$published(), "Generated summary")
  expect_equal(env$rows()$is_current, c(1, 0))

  # The rejection can be taken back while the proposal is still the newest one.
  expect_equal(env$update_validation_status(ids[[2]], "validated"), "updated")
  expect_equal(env$rows()$is_current, c(0, 1))
  expect_equal(env$update_validation_status(ids[[1]], "validated"), "superseded")
})

test_that("a key that Gemini calls invalid stops the batch after one call", {
  env <- llm_batch_env(generation = function() {
    httr2::response_json(status_code = 400L, body = list(error = list(
      code = 400L, message = "API key not valid. Please pass a valid API key.",
      status = "INVALID_ARGUMENT",
      details = list(list(reason = "API_KEY_INVALID", domain = "googleapis.com"))
    )))
  })

  expect_error(env$run(clusters = 5L), "Gemini is not usable")
  expect_equal(env$calls, "generation")
})

test_that("a bad request for one cluster does not stop the others", {
  count <- 0L
  env <- llm_batch_env(generation = function() {
    count <<- count + 1L
    if (count == 1L) gemini_error(400) else summary_answer()
  })
  result <- env$run(clusters = 2L)
  expect_equal(result$failed, 1L)
  expect_equal(result$succeeded, 1L)
})

test_that("the model chosen by an administrator is used by other processes", {
  env <- llm_batch_env()
  previous <- env$llm_setting_get("gemini_model")
  withr::defer({
    env$db_execute_statement("DELETE FROM llm_settings WHERE setting_key = 'gemini_model'")
    if (!is.na(previous)) env$llm_setting_set("gemini_model", previous)
  })
  withr::local_envvar(GEMINI_MODEL = "gemini-2.5-pro")
  env$db_execute_statement("DELETE FROM llm_settings WHERE setting_key = 'gemini_model'")
  expect_equal(env$llm_model_config_resolve()$source, "env")

  env$llm_setting_set("gemini_model", "gemini-3.1-flash-lite", updated_by = 3L)
  env$llm_setting_set("gemini_model", "gemini-2.5-flash", updated_by = 4L)

  resolved <- env$llm_model_config_resolve()
  expect_equal(resolved$model, "gemini-2.5-flash")
  expect_equal(resolved$source, "admin")
  env$run()
  expect_equal(unique(env$rows()$model_name), "gemini-2.5-flash")

  # Google shut the selected model down: generation goes on with the next choice.
  env$llm_setting_set("gemini_model", "gemini-3-pro-preview")
  resolved <- env$llm_model_config_resolve()
  expect_equal(resolved$model, "gemini-2.5-pro")
  expect_equal(resolved$source, "env")
  expect_true(resolved$valid)
  expect_match(resolved$warning, "gemini-3-pro-preview is no longer available.*gemini-2.5-pro \\(env\\)")
  expect_equal(env$run(force = TRUE)$succeeded, 1L)

  env$llm_setting_delete("gemini_model")
  resolved <- env$llm_model_config_resolve()
  expect_equal(resolved$source, "env")
  expect_true(is.na(resolved$warning))
})

test_that("the prompts on the administration page are the ones that are sent", {
  env <- llm_batch_env()
  prompts <- env$llm_prompt_examples()

  expect_named(prompts, c(
    "functional_generation", "functional_judge", "phenotype_generation", "phenotype_judge"
  ))
  for (prompt in prompts) {
    expect_equal(prompt$version, env$LLM_SUMMARY_PROMPT_VERSION)
    expect_type(prompt$template_text, "character")
  }
  expect_match(prompts$functional_generation$template_text, "Self-Verification Checklist")
  expect_match(prompts$phenotype_generation$template_text, "Example enriched phenotype")
  expect_match(prompts$functional_judge$template_text, "Example pathway")
  expect_match(prompts$phenotype_judge$template_text, "Example depleted phenotype")
})
