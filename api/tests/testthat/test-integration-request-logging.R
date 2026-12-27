# The access-log hooks on a real Plumber router with mounted sub-routers.

library(testthat)

logging_stack <- function(frame = parent.frame()) {
  env <- local_account_stack(frame)
  for (file in c(
    "functions/external-proxy-request-state.R", "functions/logging-functions.R",
    "core/request_logging.R"
  )) {
    source_api_file(file, local = FALSE, envir = env)
  }
  env$marker <- paste0("zz-log-", Sys.getpid(), "-", sample.int(1e6, 1))
  pool <- env$pool
  marker <- env$marker
  withr::defer(
    DBI::dbExecute(pool, "DELETE FROM logging WHERE file = ?", params = list(marker)),
    envir = frame, priority = "first"
  )

  child <- plumber::pr()
  child <- plumber::pr_get(child, "/item", function() "ok")
  child <- plumber::pr_post(child, "/save", function(res) {
    res$status <- 201L
    "saved"
  })
  child <- plumber::pr_post(child, "/fail", function(req) stop("no"))
  child <- plumber::pr_get(child, "/broken", function() stop("boom"))
  child <- plumber::pr_set_error(child, env$errorHandler)
  router <- plumber::pr()
  router <- plumber::pr_hook(router, "preroute", function(req) env$request_logging_preroute(req))
  router <- plumber::pr_hook(router, "postroute", function(req, res) {
    env$request_logging_postroute(req, res, marker)
  })
  router <- plumber::pr_get(router, "/api/health/", function() "up")
  env$router <- plumber::pr_mount(router, "/api/thing", child)
  env
}

call_route <- function(env, path, method = "GET", ..., body = "") {
  req <- new.env(parent = emptyenv())
  headers <- list(...)
  for (name in names(headers)) assign(name, headers[[name]], envir = req)
  req$REQUEST_METHOD <- method
  req$PATH_INFO <- path
  req$QUERY_STRING <- "?email=secret@example.org"
  rook_input <- new.env(parent = emptyenv())
  rook_input$read <- function(...) charToRaw(body)
  rook_input$rewind <- function() invisible(NULL)
  rook_input$read_lines <- function() body
  req$rook.input <- rook_input
  suppressMessages(env$router$call(req))
}

logged <- function(env) {
  DBI::dbGetQuery(
    env$pool, "SELECT * FROM logging WHERE file = ? ORDER BY id", params = list(env$marker)
  )
}

test_that("rows carry the full path of mounted routes", {
  env <- logging_stack()
  call_route(env, "/api/thing/item", REMOTE_ADDR = "10.0.0.1", HTTP_USER_AGENT = "a", HTTP_HOST = "h")
  failed <- call_route(env, "/api/thing/broken", REMOTE_ADDR = "10.0.0.1", HTTP_USER_AGENT = "a", HTTP_HOST = "h")

  rows <- logged(env)
  expect_equal(rows$path, c("/api/thing/item", "/api/thing/broken"))
  expect_equal(rows$status, c(200L, 500L))
  expect_equal(rows$query, rep("[redacted]", 2))
  expect_true(all(rows$duration >= 0))
  expect_equal(jsonlite::fromJSON(paste(failed$body, collapse = ""))$instance, "/api/thing/broken")
})

# Everything the code under `env` logs, as the console would show it.
local_log_lines <- function(env, frame = parent.frame()) {
  source_api_file("core/logging_setup.R", local = FALSE, envir = env)
  lines <- new.env()
  lines$text <- character(0)
  threshold <- logger::log_threshold()
  logger::log_threshold(logger::INFO)
  logger::log_formatter(env$log_formatter_fields)
  logger::log_layout(logger::layout_simple)
  logger::log_appender(function(line) lines$text <- c(lines$text, line))
  withr::defer({
    logger::log_threshold(threshold)
    logger::log_formatter(logger::formatter_glue)
    logger::log_appender(logger::appender_console)
  }, envir = frame)
  # Earlier test files may have stubbed the log functions globally.
  for (level in c("log_info", "log_warn", "log_error", "log_debug")) {
    env[[level]] <- getExportedValue("logger", level)
  }
  function() paste(lines$text, collapse = "\n")
}

test_that("a request body reaches the log table but not the console", {
  env <- logging_stack()
  console <- local_log_lines(env)
  typed <- "{\"comment\":\"my patient Ada\",\"password\":\"hunter2\"}"
  for (path in c("/api/thing/save", "/api/thing/fail")) {
    call_route(env, path, method = "POST", body = typed, REMOTE_ADDR = "10.0.0.1")
  }

  rows <- logged(env)
  expect_equal(rows$status, c(201L, 500L))
  expect_match(rows$post, "my patient Ada", all = TRUE)
  expect_no_match(paste(rows$post, collapse = ""), "hunter2")
  expect_match(console(), "/api/thing/save", fixed = TRUE)
  expect_match(console(), "API error [POST /api/thing/fail]", fixed = TRUE)
  expect_no_match(console(), "Ada|hunter2")
})

test_that("a taken name or address is logged without the value", {
  env <- logging_stack()
  console <- local_log_lines(env)
  account_stack_user(env, "taken")
  insert <- function(conn = NULL) {
    env$db_execute_statement(
      "INSERT INTO user (user_name, email) VALUES (?, ?)",
      list(paste0(ACCOUNT_TEST_PREFIX, "taken"), "other@acct.example"), conn = conn
    )
  }

  error <- expect_error(insert(), class = "db_statement_error")
  expect_match(conditionMessage(error), "Duplicate entry.*taken.*for key") # callers need the key name
  expect_error(env$db_with_transaction(function(conn) insert(conn)), class = "db_transaction_error")
  env$errorHandler(
    list(REQUEST_METHOD = "PUT", PATH_INFO = "/x"), list2env(list(status = 200L)), error
  )

  expect_match(console(), "refused by a unique key")
  expect_match(console(), "Transaction rolled back")
  expect_match(console(), "API error [PUT /x]", fixed = TRUE)
  expect_no_match(console(), "taken|other@acct.example")

  # Any other failure keeps its parameters: they are needed to find the cause.
  expect_error(env$db_execute_statement("UPDATE no_such_table SET a = ?", list("needle")))
  expect_match(console(), "params: needle")
})

test_that("a client without a User-Agent gets its answer and is logged", {
  env <- logging_stack()
  response <- call_route(env, "/api/thing/save", method = "POST")

  expect_equal(response$status, 201L)
  rows <- logged(env)
  expect_equal(nrow(rows), 1L)
  expect_equal(rows$agent, "-")
  expect_equal(rows$host, "-")
})

test_that("a failing log write does not change the response", {
  env <- logging_stack()
  env$log_message_to_db <- function(...) stop("logging table is locked")
  response <- call_route(env, "/api/thing/save", method = "POST")
  expect_equal(response$status, 201L)
})

test_that("health probes and preflights leave no row", {
  env <- logging_stack()
  call_route(env, "/api/health/", HTTP_USER_AGENT = "probe")
  call_route(env, "/api/thing/item", method = "OPTIONS")
  expect_equal(nrow(logged(env)), 0L)

  expect_true(env$request_is_probe("GET", "/health"))
  expect_true(env$request_is_probe("GET", "/api/health/ready"))
  expect_false(env$request_is_probe("GET", "/api/gene/healthy"))
})
