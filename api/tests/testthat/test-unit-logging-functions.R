# test-unit-logging-functions.R
# Unit tests for api/functions/logging-functions.R
#
# These tests cover pure functions in logging-functions.R that don't require
# database access.
#
# Functions tested:
# - convert_empty(): String to placeholder conversion
#
# NOT tested (requires database):
# - log_message_to_db(): see test-integration-request-logging.R

# Determine api directory path (handles testthat working directory changes)
api_dir <- if (basename(getwd()) == "testthat") {
  normalizePath(file.path(getwd(), "..", ".."))
} else if (basename(getwd()) == "tests") {
  normalizePath(file.path(getwd(), ".."))
} else if (file.exists("functions/logging-functions.R")) {
  getwd()
} else {
  normalizePath(file.path(getwd(), "api"))
}

# Source functions being tested
source(file.path(api_dir, "functions/logging-functions.R"))

# ============================================================================
# convert_empty() Tests
# ============================================================================

test_that("convert_empty returns dash for empty string", {
  result <- convert_empty("")
  expect_equal(result, "-")
})

test_that("convert_empty returns original string for non-empty input", {
  result <- convert_empty("example")
  expect_equal(result, "example")
})

test_that("convert_empty preserves spaces in non-empty strings", {
  result <- convert_empty("hello world")
  expect_equal(result, "hello world")
})

test_that("convert_empty handles single character strings", {
  expect_equal(convert_empty("a"), "a")
  expect_equal(convert_empty(" "), " ")  # Single space is NOT empty
})

test_that("convert_empty handles special characters", {
  expect_equal(convert_empty("-"), "-")
  expect_equal(convert_empty("/api/test"), "/api/test")
  expect_equal(convert_empty("user@example.com"), "user@example.com")
})

test_that("convert_empty handles numeric-like strings", {
  expect_equal(convert_empty("0"), "0")
  expect_equal(convert_empty("123"), "123")
  expect_equal(convert_empty("3.14"), "3.14")
})

test_that("convert_empty preserves the fixed query redaction marker", {
  expect_equal(convert_empty("[redacted]"), "[redacted]")
})

test_that("convert_empty accepts headers that were not sent", {
  expect_equal(convert_empty(NULL), "-")
  expect_equal(convert_empty(NA_character_), "-")
  expect_equal(convert_empty(character(0)), "-")
})
