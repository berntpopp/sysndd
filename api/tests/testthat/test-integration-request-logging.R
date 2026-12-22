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

call_route <- function(env, path, method = "GET", ...) {
  req <- new.env(parent = emptyenv())
  headers <- list(...)
  for (name in names(headers)) assign(name, headers[[name]], envir = req)
  req$REQUEST_METHOD <- method
  req$PATH_INFO <- path
  req$QUERY_STRING <- "?email=secret@example.org"
  rook_input <- new.env(parent = emptyenv())
  rook_input$read <- function(...) raw(0)
  rook_input$rewind <- function() invisible(NULL)
  rook_input$read_lines <- function() ""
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
