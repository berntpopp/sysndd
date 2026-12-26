# test-unit-import-guards.R
#
# Importers must not store, cache or import an implausible source.

library(testthat)

source_api_file("functions/external-proxy-request-state.R", local = FALSE, envir = globalenv())
source_api_file("functions/external-proxy-functions.R", local = FALSE, envir = globalenv())
source_api_file("functions/import-guards.R", local = FALSE, envir = globalenv())

local_answer <- function(status, body = "", .env = parent.frame()) {
  local_mocked_bindings(
    req_perform = function(req, ...) httr2::response(status_code = status, body = charToRaw(body)),
    .package = "httr2", .env = .env
  )
}

test_that("a replacement may not be much smaller than the current table", {
  expect_invisible(import_require_rows("other", 80, current_rows = 100))
  expect_error(import_require_rows("other", 79, current_rows = 100), "Nothing was replaced")
  expect_error(import_require_rows("other", 0), "refused")
  expect_error(import_require_rows("hgnc", 1000), "IMPORT_MIN_ROWS_HGNC")
})

test_that("an operator can accept a smaller source, but never an empty one", {
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "500")
  expect_invisible(import_require_rows("hgnc", 1000, current_rows = 45000))
  expect_error(import_require_rows("hgnc", 499), "refused")
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "0")
  expect_error(import_require_rows("hgnc", 0), "refused")
})

test_that("a rejected download leaves no file behind", {
  dir <- withr::local_tempdir()
  target <- file.path(dir, "source.2026-01-01.txt")
  reject <- function(path) stop("not the expected file", call. = FALSE)

  local_answer(200L, "<html>maintenance</html>")
  expect_error(import_download_file("https://example.org/f", target, "f", "omim", reject), "not the expected")
  local_answer(500L, "oops")
  expect_error(import_download_file("https://example.org/f", target, "f", "omim"), "HTTP 500")
  local_answer(304L)
  expect_equal(httr2::resp_status(import_download_file("https://example.org/f", target, "f", "omim")), 304L)
  expect_equal(list.files(dir, all.files = TRUE, no.. = TRUE), character(0))

  local_answer(200L, "good")
  import_download_file("https://example.org/f", target, "f", "omim")
  expect_equal(list.files(dir, all.files = TRUE, no.. = TRUE), basename(target))
})

test_that("table files are checked for shape and size", {
  withr::local_envvar(IMPORT_MIN_ROWS_MIM2GENE = "2")
  path <- withr::local_tempfile()
  writeLines(c("# header", "1\tgene\t2", "3\tgene\t4"), path)
  expect_true(import_validate_table_file(path, "mim2gene", 3))
  expect_error(import_validate_table_file(path, "mim2gene", 5), "at least 5 columns")
  expect_error(import_validate_table_file(path, "mim2gene", 3, pattern = "^nothing"), "not the expected file")
  writeLines(c("# header", "1\tgene\t2"), path)
  expect_error(import_validate_table_file(path, "mim2gene", 3), "refused")
  writeLines("<html></html>", path)
  expect_error(import_validate_table_file(path, "mim2gene", 3), "columns")
})
