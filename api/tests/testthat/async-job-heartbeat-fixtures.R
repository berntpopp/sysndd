# tests/testthat/async-job-heartbeat-fixtures.R
#
# Real durable worker processes for test-integration-async-job-heartbeat.R.
#
# Each worker is started the way docker-compose.yml starts it: as a background
# child of a non-interactive bash (which makes the child ignore SIGINT).
#
# Rollback is not possible here: the workers are separate processes and only see
# committed rows. Every test uses its own queue and removes its rows.

# Handlers of the test workers. All of them keep R busy without reporting
# progress, like one long clustering call would.
heartbeat_worker_script <- '
suppressPackageStartupMessages({library(DBI); library(RMariaDB); library(pool); library(tibble)
  library(dplyr); library(logger); library(jsonlite); library(rlang)})
settings <- jsonlite::fromJSON(Sys.getenv("HEARTBEAT_TEST_SETTINGS"))
setwd(settings$api_dir)
logger::log_threshold(logger::FATAL)
dw <- as.list(settings$db)
pool <- do.call(pool::dbPool, c(list(RMariaDB::MariaDB(), minSize = 1, maxSize = 3), dw))
for (f in c("db-helpers", "async-job-db-config", "async-job-progress", "async-job-repository",
            "async-job-heartbeat", "async-job-worker", "async-job-worker-loop")) {
  path <- file.path("functions", paste0(f, ".R"))
  if (file.exists(path)) source(path)
}
note <- function(...) cat(paste(...), "\\n", file = settings$journal, append = TRUE)
busy_until <- function(seconds, each = function() NULL) {
  end <- Sys.time() + seconds
  while (Sys.time() < end) { each(); Sys.sleep(0.05) }
}
handler <- function(cancel_mode, run) list(
  cancel_mode = cancel_mode, run = run, after_success = function(...) NULL
)
registry <- list(
  heartbeat_busy = handler("non_interruptible", function(job, payload, state, worker_config) {
    note("started", Sys.getpid())
    busy_until(payload$seconds)
    note("finished", Sys.getpid())
    list(ok = TRUE)
  }),
  heartbeat_writer = handler("best_effort", function(job, payload, state, worker_config) {
    note("started", Sys.getpid())
    # A handler that hides errors must not be able to outlive its claim.
    tryCatch(
      db_with_transaction(function(conn) {
        busy_until(payload$seconds, function() {
          db_execute_statement(
            "INSERT INTO llm_generation_log (cluster_type, cluster_number, cluster_hash, model_name,
             prompt_text, status) VALUES (\'functional\', 1, ?, \'test\', \'open transaction\', \'success\')",
            list(job$job_id[[1]]), conn = conn
          )
          db_execute_statement(
            "INSERT INTO async_job_events (job_id, event_type, event_message) VALUES (?, ?, ?)",
            list(job$job_id[[1]], "test_write", "committed")
          )
        })
      }),
      error = function(e) note("error", conditionMessage(e))
    )
    note("finished", Sys.getpid())
    list(ok = TRUE)
  })
)
async_job_worker_main(
  worker_config = list(
    worker_id = paste0("heartbeat-test-", Sys.getpid()), hostname = "test", worker_pid = Sys.getpid(),
    lease_seconds = settings$lease, job_run_lease_seconds = settings$lease,
    idle_sleep_seconds = 0.2, max_jobs_per_worker = 5L, max_worker_lifetime_seconds = 90L,
    queues = settings$queue, drain_file = ""
  ),
  registry = registry
)
note("worker-exit", Sys.getpid())
'

heartbeat_await <- function(condition, timeout = 60) {
  end <- Sys.time() + timeout
  while (Sys.time() < end) {
    if (isTRUE(condition())) {
      return(TRUE)
    }
    Sys.sleep(0.2)
  }
  FALSE
}

#' One isolated queue with its journal file and worker processes.
heartbeat_fixture <- function(lease = 6L, api_dir = get_api_dir(), envir = parent.frame()) {
  db <- get_test_config()[c("dbname", "host", "user", "password", "port")]
  con <- get_test_db_connection()
  queue <- paste0("heartbeat-", substr(uuid::UUIDgenerate(), 1, 8))
  journal <- tempfile("heartbeat-journal-")
  file.create(journal)
  script <- tempfile("heartbeat-worker-", fileext = ".R")
  writeLines(heartbeat_worker_script, script)
  workers <- list()

  withr::defer(
    {
      for (worker in workers) worker$kill_tree()
      DBI::dbExecute(con, "DELETE FROM async_jobs WHERE queue_name = ?", params = list(queue))
      DBI::dbDisconnect(con)
    },
    envir = envir
  )

  list(
    con = con,
    start_worker = function() {
      settings <- jsonlite::toJSON(
        list(api_dir = api_dir, db = db, queue = queue, lease = lease, journal = journal),
        auto_unbox = TRUE
      )
      worker <- processx::process$new(
        "bash",
        c("-c", '"$0" --vanilla "$1" & wait $!', file.path(R.home("bin"), "Rscript"), script),
        env = c("current",
          HEARTBEAT_TEST_SETTINGS = as.character(settings),
          R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep)
        ),
        stdout = paste0(journal, ".log"), stderr = "2>&1", cleanup_tree = TRUE
      )
      workers[[length(workers) + 1L]] <<- worker
      worker
    },
    submit = function(job_type, seconds, max_attempts = 3L) {
      job_id <- uuid::UUIDgenerate()
      DBI::dbExecute(
        con,
        paste(
          "INSERT INTO async_jobs (job_id, job_type, queue_name, status, request_hash,",
          "request_payload_json, max_attempts, scheduled_at)",
          "VALUES (?, ?, ?, 'queued', SHA2(?, 256), ?, ?, CURRENT_TIMESTAMP(6))"
        ),
        params = list(
          job_id, job_type, queue, job_id,
          as.character(jsonlite::toJSON(list(seconds = seconds), auto_unbox = TRUE)), max_attempts
        )
      )
      job_id
    },
    job = function(job_id) {
      DBI::dbGetQuery(con, "SELECT * FROM async_jobs WHERE job_id = ?", params = list(job_id))
    },
    events = function(job_id, event_type) {
      as.integer(DBI::dbGetQuery(
        con, "SELECT COUNT(*) AS n FROM async_job_events WHERE job_id = ? AND event_type = ?",
        params = list(job_id, event_type)
      )$n)
    },
    uncommitted_rows = function(job_id) {
      as.integer(DBI::dbGetQuery(
        con, "SELECT COUNT(*) AS n FROM llm_generation_log WHERE cluster_hash = ?",
        params = list(job_id)
      )$n)
    },
    journal = function(word) {
      lines <- strsplit(trimws(readLines(journal, warn = FALSE)), " ")
      as.integer(unlist(lapply(lines, function(line) if (line[[1]] == word) line[[2]])))
    },
    log = function() paste(readLines(paste0(journal, ".log"), warn = FALSE), collapse = "\n"),
    connections = function() {
      as.integer(DBI::dbGetQuery(
        con, "SELECT COUNT(*) AS n FROM information_schema.processlist WHERE db = DATABASE()"
      )$n)
    }
  )
}

heartbeat_process_alive <- function(pid) {
  pid %in% ps::ps_pids() &&
    !identical(tryCatch(ps::ps_status(ps::ps_handle(pid)), error = function(e) "zombie"), "zombie")
}

#' The heartbeat process(es) of a worker, by parent pid.
heartbeat_children <- function(worker_pid) {
  handle <- tryCatch(ps::ps_handle(worker_pid), error = function(e) NULL)
  if (is.null(handle)) {
    return(integer())
  }
  vapply(ps::ps_children(handle), ps::ps_pid, integer(1))
}
