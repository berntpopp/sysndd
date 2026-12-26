source("bootstrap/init_libraries.R", local = FALSE)
source("bootstrap/create_pool.R", local = FALSE)
source("bootstrap/load_modules.R", local = FALSE)

bootstrap_init_libraries()
bootstrap_load_modules()
source("bootstrap/init_cache.R", local = FALSE)
bootstrap_init_cache_version()
bootstrap_bind_memoised(envir = .GlobalEnv)

# Initialize the `version_json` global so snapshot generator provenance
# (resolve_app_version(), #585) records a real application version in the worker,
# mirroring api/start_sysndd_api.R:107 / bootstrap/init_globals.R:56. Read relative
# to the worker's launch cwd (the api dir) BEFORE any setwd(dw$workdir) below.
# resolve_app_version()'s env/cwd fallbacks are defense-in-depth if this is absent.
version_json <- tryCatch(
  jsonlite::fromJSON("version_spec.json"),
  error = function(e) list(version = "unknown")
)

env_mode <- Sys.getenv("ENVIRONMENT", "local")

if (tolower(env_mode) == "production") {
  Sys.setenv(API_CONFIG = "sysndd_db")
} else if (tolower(env_mode) == "development") {
  Sys.setenv(API_CONFIG = "sysndd_db_dev")
} else {
  Sys.setenv(API_CONFIG = "sysndd_db_local")
}

dw <- config::get(Sys.getenv("API_CONFIG"))

if (!is.null(dw$workdir)) {
  setwd(dw$workdir)
}

log_formatter(log_formatter_fields)

pool <- bootstrap_create_pool(dw)
on.exit(pool::poolClose(pool), add = TRUE)

# A drain file that exists now is a stop signal that arrived during startup, so it
# must stay. The container command removes an old one before it starts R.
worker_config <- async_job_worker_config_from_env()

# Remove any mode-0600 MySQL option files a previously-crashed worker left
# behind (#535 P1-1 L1). Best-effort.
if (exists("async_job_backup_cleanup_stale_option_files")) {
  async_job_backup_cleanup_stale_option_files()
}
message(sprintf(
  "[async-worker] starting worker_id=%s queues=%s",
  worker_config$worker_id,
  paste(worker_config$queues, collapse = ",")
))

tryCatch(
  async_job_worker_main(worker_config = worker_config),
  finally = {
    if (exists("pool") && inherits(pool, "Pool") && pool::dbIsValid(pool)) {
      message("[async-worker] shutting down, closing database pool")
      try(pool::poolClose(pool), silent = TRUE)
    }
  }
)
