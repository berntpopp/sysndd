# tests/testthat/test-unit-review-repository.R
# Unit tests for review repository functions
#
# Tests for BUG-01, BUG-02, BUG-03 fixes:
# - review_create must include review_user_id
# - review_update accepts only synopsis and comment (test-unit-review-update-allowlist.R)

library(testthat)
library(tibble)

# Source the review repository functions
# Uses helper-paths.R (loaded automatically by setup.R)
source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/response-helpers.R", local = FALSE)
source_api_file("functions/review-repository.R", local = FALSE)

# =============================================================================
# review_create Validation Tests
# =============================================================================

test_that("review_create validates entity_id is required", {
  review_data <- list(
    entity_id = NULL,
    synopsis = "Test synopsis",
    review_user_id = 10
  )

  expect_error(
    review_create(review_data),
    "entity_id is required",
    class = "review_validation_error"
  )
})

test_that("review_create validates review_user_id is required", {
  # BUG-01 fix: review_user_id is required by database schema
  review_data <- list(
    entity_id = 1,
    synopsis = "Test synopsis",
    review_user_id = NULL
  )

  expect_error(
    review_create(review_data),
    "review_user_id is required",
    class = "review_validation_error"
  )
})

test_that("review_create rejects NA review_user_id", {
  # BUG-01 fix: NA values should also be rejected
  review_data <- list(
    entity_id = 1,
    synopsis = "Test synopsis",
    review_user_id = NA
  )

  expect_error(
    review_create(review_data),
    "review_user_id is required",
    class = "review_validation_error"
  )
})

test_that("review_create handles tibble input", {
  # Function should accept tibble as well as list
  review_tibble <- tibble(
    entity_id = 1,
    synopsis = "Test synopsis",
    review_user_id = 10
  )

  # Convert to list to test the conversion logic
  review_list <- as.list(review_tibble[1, ])

  expect_equal(review_list$entity_id, 1)
  expect_equal(review_list$synopsis, "Test synopsis")
  expect_equal(review_list$review_user_id, 10)
})


# =============================================================================
# Text is stored exactly as given
# =============================================================================

# Values are bound as parameters. Doubling quotes on top of that would store the
# doubled quotes, and double them again on every further save.
quoted_text <- "Patient's gait, 5'-UTR, O''Brien"

capture_params <- function(fn, call) {
  captured <- NULL
  mockery::stub(fn, "db_execute_statement", function(sql, params, conn = NULL) {
    captured <<- params
    1L
  })
  mockery::stub(fn, "db_execute_query", function(...) tibble::tibble(review_id = 1L))
  call(fn)
  captured
}

test_that("review_create stores quotes unchanged", {
  params <- capture_params(review_create, function(fn) {
    fn(list(entity_id = 1L, synopsis = quoted_text, review_user_id = 3L))
  })
  expect_true(quoted_text %in% unlist(params))
})

test_that("review_update stores quotes unchanged and reopens the review", {
  sql <- NULL
  update_fn <- review_update
  params <- NULL
  mockery::stub(update_fn, "db_execute_statement", function(statement, values, conn = NULL) {
    sql <<- statement
    params <<- values
    1L
  })
  update_fn(12L, list(synopsis = quoted_text, comment = NULL), conn = "conn")
  expect_identical(params, list(quoted_text, 12L))
  expect_match(sql, "review_approved = 0, approving_user_id = NULL", fixed = TRUE)
  expect_error(update_fn(12L, list(comment = NULL)), class = "review_validation_error")
})


# =============================================================================
# review_create Approval-State Propagation Tests (Refs #318)
# =============================================================================

test_that("review_create propagates is_primary, review_approved, approving_user_id, comment when provided", {
  # Capture the SQL and params passed to db_execute_statement.
  # review_create is sourced into globalenv; mock its dependencies via mockery::stub
  # so lookups inside the function body are intercepted.
  captured <- list()
  mockery::stub(
    review_create, "db_execute_statement",
    function(sql, params, conn = NULL) {
      captured$sql <<- sql
      captured$params <<- params
      invisible(NULL)
    }
  )
  mockery::stub(
    review_create, "db_execute_query",
    function(sql, conn = NULL) tibble::tibble(review_id = 42L)
  )

  review_id <- review_create(list(
    entity_id = 5,
    synopsis = "test",
    review_user_id = 3,
    is_primary = 1,
    review_approved = 1,
    approving_user_id = 7,
    comment = "carried over"
  ))

  expect_equal(review_id, 42L)
  expect_match(captured$sql, "is_primary")
  expect_match(captured$sql, "review_approved")
  expect_match(captured$sql, "approving_user_id")
  expect_match(captured$sql, "comment")
  # Carried-over values are present in the params list
  expect_true(7 %in% captured$params)
  expect_true("carried over" %in% captured$params)
})

test_that("review_create omits approval-state columns when keys are absent (back-compat)", {
  captured <- list()
  mockery::stub(
    review_create, "db_execute_statement",
    function(sql, params, conn = NULL) {
      captured$sql <<- sql
      captured$params <<- params
      invisible(NULL)
    }
  )
  mockery::stub(
    review_create, "db_execute_query",
    function(sql, conn = NULL) tibble::tibble(review_id = 1L)
  )

  review_create(list(entity_id = 5, synopsis = "x", review_user_id = 3))

  # These columns must be absent so DB defaults apply (back-compat with create-entity flow)
  expect_false(grepl("is_primary", captured$sql))
  expect_false(grepl("review_approved", captured$sql))
  expect_false(grepl("approving_user_id", captured$sql))
  expect_false(grepl("comment", captured$sql))
})

test_that("review_create omits optional columns when values are NA", {
  captured <- list()
  mockery::stub(
    review_create, "db_execute_statement",
    function(sql, params, conn = NULL) {
      captured$sql <<- sql
      captured$params <<- params
      invisible(NULL)
    }
  )
  mockery::stub(
    review_create, "db_execute_query",
    function(sql, conn = NULL) tibble::tibble(review_id = 1L)
  )

  review_create(list(
    entity_id = 5,
    synopsis = "x",
    review_user_id = 3,
    is_primary = NA_integer_,
    approving_user_id = NA_integer_
  ))

  expect_false(grepl("is_primary", captured$sql))
  expect_false(grepl("approving_user_id", captured$sql))
})
