# What a log line looks like after core/logging_setup.R is applied.

library(testthat)
library(logger)

source_api_file("core/logging_setup.R", local = FALSE)

# Other files stub these globally, and an earlier one may have set a threshold.
log_info <- logger::log_info
log_warn <- logger::log_warn

reset_logger <- function() {
  log_formatter(formatter_glue)
  log_appender(appender_console)
  log_layout(layout_simple)
}

capture_log <- function(expr) {
  withr::defer(reset_logger())
  lines <- character(0)
  withr::defer(log_threshold(log_threshold()))
  log_threshold(INFO)
  log_formatter(log_formatter_fields)
  log_layout(layout_simple)
  log_appender(function(line) lines <<- c(lines, line))
  force(expr)
  sub("^[A-Z]+ \\[[^]]+\\] ", "", lines)
}

test_that("named fields reach the log line", {
  expect_equal(
    capture_log(log_warn("Insufficient privileges", user_id = 7L, path = "/api/user/list")),
    "Insufficient privileges | user_id=7, path=/api/user/list"
  )
  expect_equal(capture_log(log_info("Batch", ids = 1:3, gone = NULL)), "Batch | ids=1,2,3, gone=NULL")
})

test_that("glue templates still work and do not repeat their fields", {
  id <- 5
  expect_equal(capture_log(log_info("user {id} saved")), "user 5 saved")
  expect_equal(capture_log(log_info("n is {n}", n = 4, extra = "x")), "n is 4 | extra=x")
  expect_equal(capture_log(log_info(paste0("a {id} ", "b"))), "a 5 b")
})

test_that("request data in a message is never evaluated", {
  ran <- FALSE
  touch <- function() ran <<- TRUE
  from_client <- "{touch()}"
  expect_equal(capture_log(log_info(paste("Bad input:", from_client))), "Bad input: {touch()}")
  expect_equal(capture_log(log_info(from_client)), "{touch()}")
  expect_equal(capture_log(log_info("Bad input: {from_client}")), "Bad input: {touch()}")
  expect_equal(capture_log(log_info("Bad input", value = from_client)), "Bad input | value={touch()}")
  expect_false(ran)
})

test_that("secrets are redacted and one message stays one line", {
  expect_equal(
    capture_log(log_info("Signed in", password = "hunter2", refresh_token = "abc", HTTP_AUTHORIZATION = "x")),
    "Signed in | password=[REDACTED], refresh_token=[REDACTED], HTTP_AUTHORIZATION=[REDACTED]"
  )
  expect_equal(capture_log(log_info("name", name = "a\nERROR forged")), "name | name=a ERROR forged")
})

test_that("a message that cannot be formatted is logged as written", {
  expect_equal(capture_log(log_info("value {does_not_exist}")), "value {does_not_exist}")
  expect_equal(capture_log(log_info("value {NULL}")), "value {NULL}")
  expect_equal(capture_log(log_info(skip_formatter("raw {x}"))), "raw {x}")
})

test_that("configured logging reaches the console and the file", {
  file <- withr::local_tempfile()
  withr::defer(reset_logger())
  configure_api_logging(file)
  console <- capture.output(
    capture.output(log_info("Visible", user_id = 1L), type = "message"),
    type = "output"
  )
  expect_match(paste(console, collapse = " "), "Visible | user_id=1", fixed = TRUE)
  expect_match(readLines(file), "Visible | user_id=1", fixed = TRUE)
})
