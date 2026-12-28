# tests/testthat/test-unit-audit-backend-fixes.R
#
# Targeted unit tests for backend, DB-migration, and nightly-CI fixes.
# Pure host tests (no live database required).

library(testthat)

.audit_parse_endpoint_handler <- function(rel_path, decorator_pattern) {
  full_path <- file.path(get_api_dir(), rel_path)
  lines <- readLines(full_path, warn = FALSE)
  idx <- grep(decorator_pattern, lines, perl = TRUE)
  stopifnot(length(idx) == 1L)
  fn_start <- idx + 1L
  while (fn_start <= length(lines) && !grepl("^function\\s*\\(", lines[[fn_start]])) {
    fn_start <- fn_start + 1L
  }
  exprs <- parse(text = paste(lines[fn_start:length(lines)], collapse = "\n"))
  exprs[[1L]]
}

test_that("bootstrap_init_cache_version honours CACHE_DIR and falls back to /app/cache", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "bootstrap", "init_cache.R"), envir = env)

  tmp_cache <- tempfile("sysndd_cache_dir_")
  on.exit(unlink(tmp_cache, recursive = TRUE, force = TRUE), add = TRUE)

  old_cache_dir <- Sys.getenv("CACHE_DIR", unset = NA_character_)
  old_cache_ver <- Sys.getenv("CACHE_VERSION", unset = NA_character_)
  on.exit({
    if (is.na(old_cache_dir)) Sys.unsetenv("CACHE_DIR") else Sys.setenv(CACHE_DIR = old_cache_dir)
    if (is.na(old_cache_ver)) Sys.unsetenv("CACHE_VERSION") else Sys.setenv(CACHE_VERSION = old_cache_ver)
  }, add = TRUE)

  Sys.setenv(CACHE_DIR = "")
  expect_identical(env$.bootstrap_default_cache_dir(), "/app/cache")

  Sys.setenv(CACHE_DIR = tmp_cache, CACHE_VERSION = "42")
  expect_identical(env$.bootstrap_default_cache_dir(), tmp_cache)
  expect_identical(suppressWarnings(env$bootstrap_init_cache_version()), "42")
  expect_true(file.exists(file.path(tmp_cache, ".cache_version")))
  expect_identical(readLines(file.path(tmp_cache, ".cache_version"), warn = FALSE), "42")
})

test_that("ci-start-test-api.sh exports writable cache directories", {
  script_path <- file.path(dirname(get_api_dir()), "scripts", "ci-start-test-api.sh")
  script <- paste(readLines(script_path, warn = FALSE), collapse = "\n")
  expect_match(script, 'CACHE_DIR="\\$RUNTIME/cache"', perl = TRUE)
  expect_match(script, 'EXTERNAL_PROXY_CACHE_DIR="\\$RUNTIME/cache/external"', perl = TRUE)
  expect_match(script, 'NETWORK_LAYOUT_CACHE_DIR="\\$RUNTIME/cache/network_layouts"', perl = TRUE)
})

test_that("mcp_verify_insert_manifest binds ANALYSIS_SNAPSHOT_SCHEMA_VERSION", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "functions", "analysis-snapshot-presets.R"), envir = env)
  sys.source(file.path(get_api_dir(), "scripts", "verify-mcp-select-principal-fixtures.R"), envir = env)

  captured <- list()
  env$mcp_verify_exec <- function(conn, sql, params = list()) {
    captured$sql <<- sql
    captured$params <<- params
    1L
  }
  env$mcp_verify_query <- function(conn, sql, params = list()) {
    data.frame(id = 77L)
  }

  normalized <- list(
    analysis_type = "phenotype_clusters",
    parameter_hash = strrep("a", 64L),
    data_class = "curated_derived_analysis",
    parameters_json = "{}"
  )
  id <- env$mcp_verify_insert_manifest(NULL, normalized, "v-test")
  expect_identical(id, 77)
  expect_false(grepl("'1.2'", captured$sql, fixed = TRUE))
  expect_identical(captured$params[[3L]], env$ANALYSIS_SNAPSHOT_SCHEMA_VERSION)
})

test_that("db_execute_query and db_execute_statement clear results BEFORE returning pooled connections", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "functions", "db-helpers.R"), envir = env)

  events <- character(0)
  fake_pool <- structure(list(), class = "Pool")
  fake_conn <- structure(list(), class = "DBIConnection")
  fake_res <- structure(list(), class = "DBIResult")

  local_mocked_bindings(
    poolCheckout = function(pool) {
      events <<- c(events, "poolCheckout")
      fake_conn
    },
    poolReturn = function(object) {
      events <<- c(events, "poolReturn")
      invisible(NULL)
    },
    .package = "pool"
  )

  # Happy path: db_execute_query
  local_mocked_bindings(
    dbSendQuery = function(conn, statement, ...) {
      events <<- c(events, "dbSendQuery")
      fake_res
    },
    dbBind = function(res, params, ...) {
      events <<- c(events, "dbBind")
      invisible(res)
    },
    dbFetch = function(res, ...) {
      events <<- c(events, "dbFetch")
      data.frame(ok = 1L)
    },
    dbClearResult = function(res, ...) {
      events <<- c(events, "dbClearResult")
      TRUE
    },
    .package = "DBI"
  )

  out <- env$db_execute_query("SELECT ?", list(1L), conn = fake_pool)
  expect_equal(out$ok, 1L)
  expect_lt(match("dbClearResult", events), match("poolReturn", events))

  # Error path: db_execute_statement fails during dbBind
  events <- character(0)
  local_mocked_bindings(
    dbSendStatement = function(conn, statement, ...) {
      events <<- c(events, "dbSendStatement")
      fake_res
    },
    dbBind = function(res, params, ...) {
      events <<- c(events, "dbBind_fail")
      stop("bind error")
    },
    dbClearResult = function(res, ...) {
      events <<- c(events, "dbClearResult")
      TRUE
    },
    .package = "DBI"
  )

  expect_error(
    env$db_execute_statement("UPDATE t SET a = ?", list(1L), conn = fake_pool),
    class = "db_statement_error"
  )
  expect_lt(match("dbClearResult", events), match("poolReturn", events))
})

test_that("bootstrap_run_migrations releases advisory lock BEFORE returning pooled connection", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "bootstrap", "run_migrations.R"), envir = env)

  events <- character(0)
  fake_pool <- structure(list(), class = "Pool")
  fake_conn <- structure(list(), class = "DBIConnection")

  env$validate_migration_manifest <- function(...) list(ok = TRUE)
  call_num <- 0L
  env$get_pending_migrations <- function(...) {
    call_num <<- call_num + 1L
    if (call_num == 1L) "068_create_missing_runtime_views.sql" else character(0)
  }
  env$get_applied_migrations <- function(...) character(65L)
  env$acquire_migration_lock <- function(conn, timeout = 30) {
    events <<- c(events, "acquire_lock")
    TRUE
  }
  env$release_migration_lock <- function(conn) {
    events <<- c(events, "release_lock")
    TRUE
  }

  local_mocked_bindings(
    poolCheckout = function(pool) {
      events <<- c(events, "poolCheckout")
      fake_conn
    },
    poolReturn = function(object) {
      events <<- c(events, "poolReturn")
      invisible(NULL)
    },
    .package = "pool"
  )

  status <- env$bootstrap_run_migrations(fake_pool)
  expect_true(isTRUE(status$lock_acquired))
  expect_lt(match("release_lock", events), match("poolReturn", events))
})

test_that("GET /api/gene/<gene_input> rejects invalid input_type with 400 before DB access", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "core", "errors.R"), envir = env)
  env$pool <- structure(list(), class = "unreachable_pool")

  handler <- eval(.audit_parse_endpoint_handler("endpoints/gene_endpoints.R", "^#\\*\\s*@get\\s+/<gene_input>"), env)

  expect_error(handler("BRCA1", input_type = "invalid"), class = "error_400")
  expect_error(handler("BRCA1", input_type = ""), class = "error_400")
  expect_error(handler("BRCA1", input_type = NA_character_), class = "error_400")
})

test_that("generate_xlsx_bin uses unique temp files and leaves no residue in tempdir", {
  skip_if_not_installed("writexl")
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "functions", "data-helpers.R"), envir = env)

  base_name <- "audit_xlsx_unique_test"
  before <- list.files(tempdir(), pattern = paste0("^", base_name))

  payload <- list(
    data = tibble::tibble(id = 1:2, symbol = c("BRCA1", "TP53")),
    meta = tibble::tibble(totalItems = 2L),
    links = list(self = "/api/gene")
  )

  bin <- env$generate_xlsx_bin(payload, base_name)
  expect_true(is.raw(bin))
  expect_gt(length(bin), 0L)
  # ZIP magic bytes ("PK\x03\x04") for xlsx
  expect_identical(bin[1:2], charToRaw("PK"))

  after <- list.files(tempdir(), pattern = paste0("^", base_name))
  expect_identical(after, before)
  expect_false(file.exists(file.path(tempdir(), paste0(base_name, ".xlsx"))))
})

test_that("migration 068 codifies missing runtime views and advances manifest cleanly", {
  migrations_dir <- file.path(dirname(get_api_dir()), "db", "migrations")
  m068_path <- file.path(migrations_dir, "068_create_missing_runtime_views.sql")
  expect_true(file.exists(m068_path))

  sql <- paste(readLines(m068_path, warn = FALSE), collapse = "\n")
  expect_match(sql, "VIEW `search_mode_of_inheritance_list_view` AS", fixed = TRUE)
  expect_match(sql, "VIEW `pubtator_human_gene_entity_view` AS", fixed = TRUE)
  expect_match(sql, "SQL SECURITY INVOKER", fixed = TRUE)
  expect_false(grepl("sysndd_db\\.", sql))

  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "functions", "migration-manifest.R"), envir = env)
  sys.source(file.path(get_api_dir(), "functions", "migration-state-repository.R"), envir = env)
  sys.source(file.path(get_api_dir(), "functions", "migration-runner.R"), envir = env)

  res <- env$validate_migration_manifest(migrations_dir = migrations_dir)
  expect_true(res$ok)
  expect_identical(res$latest, "068_create_missing_runtime_views.sql")
  expect_identical(res$count, 65L)
})

test_that("publication_endpoints declares /validate/<pmid> before <pmid> with no duplicate <pmid>", {
  lines <- readLines(file.path(get_api_dir(), "endpoints", "publication_endpoints.R"), warn = FALSE)
  validate_idx <- grep("^#\\*\\s*@get\\s+/validate/<pmid>\\s*$", lines, perl = TRUE)
  pmid_idx <- grep("^#\\*\\s*@get\\s+<pmid>\\s*$", lines, perl = TRUE)

  expect_length(validate_idx, 1L)
  expect_length(pmid_idx, 1L)
  expect_lt(validate_idx[[1L]], pmid_idx[[1L]])
})

test_that("PUT /api/ontology/variant/update handles NULL DB fields without crashing and hides raw DB errors", {
  env <- new.env(parent = globalenv())
  env$require_role <- function(req, res, role) invisible(TRUE)

  handler <- eval(.audit_parse_endpoint_handler("endpoints/ontology_endpoints.R", "^#\\*\\s*@put\\s+variant/update"), env)

  # 1) Unchanged row containing NULL/NA columns returns 200 "No changes detected"
  env$db_execute_query <- function(sql, params) {
    tibble::tibble(
      vario_id = "VariO:0001",
      vario_name = "variation",
      definition = NA_character_,
      obsolete = 0L,
      is_active = 1L,
      sort = NA_integer_,
      update_date = NA_character_
    )
  }
  stmt_called <- FALSE
  env$db_execute_statement <- function(sql, params) {
    stmt_called <<- TRUE
    1L
  }

  req <- list(argsBody = list(ontology_details = list(
    vario_id = "VariO:0001",
    definition = NULL,
    sort = NA
  )))
  res <- new.env(parent = emptyenv())
  out_same <- handler(req, res)
  expect_identical(res$status, 200)
  expect_match(out_same$message, "No changes detected", fixed = TRUE)
  expect_false(stmt_called)

  # 2) Updating a previously-NULL column executes UPDATE cleanly
  req_change <- list(argsBody = list(ontology_details = list(
    vario_id = "VariO:0001",
    definition = "New definition",
    sort = 5L
  )))
  res2 <- new.env(parent = emptyenv())
  out_changed <- handler(req_change, res2)
  expect_true(stmt_called)
  expect_match(out_changed$message, "updated successfully", fixed = TRUE)

  # 3) DB failure returns sanitized 500 without leaking SQL details
  env$db_execute_statement <- function(sql, params) {
    stop("SUPER_SECRET_SQL_INTERNAL_DETAIL")
  }
  res3 <- new.env(parent = emptyenv())
  out_err <- handler(req_change, res3)
  expect_identical(res3$status, 500)
  expect_identical(out_err, list(error = "Failed to update ontology details."))
  expect_false(grepl("SUPER_SECRET_SQL_INTERNAL_DETAIL", paste(unlist(out_err), collapse = " ")))
})

test_that("svc_re_review_submit rejects empty allowed-fields payload with 400", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "core", "errors.R"), envir = env)
  sys.source(file.path(get_api_dir(), "services", "re-review-selection-service.R"), envir = env)
  sys.source(file.path(get_api_dir(), "services", "re-review-workflow-endpoint-service.R"), envir = env)

  env$re_review_require_access <- function(...) invisible(TRUE)
  env$db_execute_statement <- function(...) stop("must not execute empty SET SQL")

  expect_error(
    env$svc_re_review_submit(
      list(re_review_entity_id = 10L, not_an_allowed_field = 1L),
      user_id = 1L,
      user_role = "Curator"
    ),
    class = "error_400"
  )
})

test_that("corsFilter blocks localhost origins in production unless explicitly allowlisted", {
  env <- new.env(parent = globalenv())
  sys.source(file.path(get_api_dir(), "core", "filters.R"), envir = env)
  env$log_debug <- function(...) invisible(NULL)
  env$log_warn <- function(...) invisible(NULL)

  old_env <- Sys.getenv("ENVIRONMENT", unset = NA_character_)
  old_cors <- Sys.getenv("CORS_ALLOWED_ORIGINS", unset = NA_character_)
  on.exit({
    if (is.na(old_env)) Sys.unsetenv("ENVIRONMENT") else Sys.setenv(ENVIRONMENT = old_env)
    if (is.na(old_cors)) Sys.unsetenv("CORS_ALLOWED_ORIGINS") else Sys.setenv(CORS_ALLOWED_ORIGINS = old_cors)
  }, add = TRUE)

  make_res <- function() {
    res <- new.env(parent = emptyenv())
    res$headers <- list()
    res$status <- 200L
    res$setHeader <- function(k, v) res$headers[[k]] <- v
    res
  }

  Sys.setenv(ENVIRONMENT = "production", CORS_ALLOWED_ORIGINS = "https://sysndd.dbmr.unibe.ch")

  # Localhost origin blocked in production
  res_local <- make_res()
  body_local <- env$corsFilter(list(HTTP_ORIGIN = "http://localhost:5173", REQUEST_METHOD = "GET"), res_local)
  expect_identical(res_local$status, 403)
  expect_identical(body_local$title, "Forbidden")
  expect_null(res_local$headers[["Access-Control-Allow-Origin"]])

  # Configured prod origin allowed in production (OPTIONS returns 204 without plumber::forward())
  res_prod <- make_res()
  env$corsFilter(list(HTTP_ORIGIN = "https://sysndd.dbmr.unibe.ch", REQUEST_METHOD = "OPTIONS"), res_prod)
  expect_identical(res_prod$status, 204)
  expect_identical(res_prod$headers[["Access-Control-Allow-Origin"]], "https://sysndd.dbmr.unibe.ch")
  expect_identical(res_prod$headers[["Access-Control-Allow-Credentials"]], "true")

  # Local mode still allows localhost:5173
  Sys.setenv(ENVIRONMENT = "local", CORS_ALLOWED_ORIGINS = "")
  res_dev <- make_res()
  env$corsFilter(list(HTTP_ORIGIN = "http://localhost:5173", REQUEST_METHOD = "OPTIONS"), res_dev)
  expect_identical(res_dev$status, 204)
  expect_identical(res_dev$headers[["Access-Control-Allow-Origin"]], "http://localhost:5173")
})

test_that("setup_workers.R sources all required modules and every referenced file exists", {
  setup_path <- file.path(get_api_dir(), "bootstrap", "setup_workers.R")
  lines <- readLines(setup_path, warn = FALSE)
  matches <- regmatches(lines, regexpr('source\\("/app/([^"]+)"', lines, perl = TRUE))
  rel_paths <- sub('^source\\("/app/([^"]+)"$', "\\1", matches)

  expect_gt(length(rel_paths), 40L)
  for (rel in rel_paths) {
    expect_true(file.exists(file.path(get_api_dir(), rel)), info = rel)
  }

  for (required in c(
    "functions/syndromicity-repository.R",
    "functions/syndromicity-snapshot.R",
    "functions/external-proxy-circuit-breaker.R",
    "functions/db-transaction-scope.R",
    "functions/analysis-snapshot-coherence.R",
    "functions/llm-judge-prompts.R"
  )) {
    expect_true(required %in% rel_paths, info = required)
  }
})
