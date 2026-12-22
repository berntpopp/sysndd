# tests/testthat/test-unit-review-update-allowlist.R
#
# review_update() builds its UPDATE ... SET clause from names(updates), so it
# accepts only the columns an edit may change. Approval state, authorship and
# the owning entity are not among them: a caller that could pass
# `review_approved` or `is_primary` would publish without an approval.
#
# Pure (rejection runs before any SQL) — runs on host.

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/response-helpers.R", local = FALSE)
if (!requireNamespace("logger", quietly = TRUE)) {
  stop("logger package not available — cannot run review-repository tests")
}
source_api_file("functions/review-repository.R", local = FALSE)

test_that("review_update rejects injection + unknown column names", {
  skip_if_not(exists("review_update"))
  expect_error(review_update(1, list("synopsis = x, y" = "z")))  # SQL-identifier injection
  expect_error(review_update(1, list(bogus_col = "x")))          # unknown column
  expect_error(review_update(1, list(synopsis = "ok", evil = "y"))) # mixed valid+invalid
})

test_that("review_update cannot change approval state, authorship or the entity", {
  protected <- list(
    review_approved = 1L, is_primary = 1L, approving_user_id = 3L, review_user_id = 3L,
    entity_id = 5L, review_id = 6L
  )
  for (field in names(protected)) {
    expect_error(
      review_update(1, c(list(synopsis = "ok"), protected[field])),
      class = "error_400", info = field
    )
  }
})
