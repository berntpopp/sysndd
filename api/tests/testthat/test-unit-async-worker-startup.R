# tests/testthat/test-unit-async-worker-startup.R
#
# Runs the real start_async_worker.R in its own process, with stand-ins for the
# bootstrap files and the worker loop.

library(testthat)

test_that("a stop signal that arrives during startup reaches the worker loop", {
  skip_if_not_installed("config")
  dir <- withr::local_tempdir()
  dir.create(file.path(dir, "bootstrap"))
  file.copy(file.path(get_api_dir(), "start_async_worker.R"), dir)
  writeLines(c("default:", "  dbname: none", "sysndd_db_local:", "  dbname: none"), file.path(dir, "config.yml"))
  writeLines('{"version": "0.0.0"}', file.path(dir, "version_spec.json"))
  writeLines(
    "bootstrap_init_libraries <- function() invisible(NULL)",
    file.path(dir, "bootstrap", "init_libraries.R")
  )
  writeLines(
    "bootstrap_create_pool <- function(dw) structure(list(), class = 'stub')",
    file.path(dir, "bootstrap", "create_pool.R")
  )
  writeLines(c(
    "bootstrap_init_cache_version <- function() invisible(NULL)",
    "bootstrap_bind_memoised <- function(envir) invisible(NULL)"
  ), file.path(dir, "bootstrap", "init_cache.R"))
  # The signal arrives while the worker loads its code.
  writeLines(c(
    "bootstrap_load_modules <- function() file.create(Sys.getenv('ASYNC_JOB_DRAIN_FILE'))",
    "log_formatter <- function(...) invisible(NULL)",
    "log_formatter_fields <- NULL",
    "async_job_worker_config_from_env <- function() list(",
    "  worker_id = 'w', queues = 'default', drain_file = Sys.getenv('ASYNC_JOB_DRAIN_FILE'))",
    "async_job_worker_main <- function(worker_config) {",
    "  cat('drain requested:', file.exists(worker_config$drain_file), '\\n')",
    "}"
  ), file.path(dir, "bootstrap", "load_modules.R"))

  withr::local_dir(dir)
  withr::local_envvar(
    ENVIRONMENT = "local", ASYNC_JOB_DRAIN_FILE = file.path(dir, "drain"),
    R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep), R_PROFILE_USER = ""
  )
  output <- suppressWarnings(system2(
    file.path(R.home("bin"), "Rscript"), "start_async_worker.R",
    stdout = TRUE, stderr = TRUE
  ))
  expect_true("drain requested: TRUE " %in% output, info = paste(output, collapse = "\n"))
})
