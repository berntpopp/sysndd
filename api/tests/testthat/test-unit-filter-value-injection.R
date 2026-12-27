# tests/testthat/test-unit-filter-value-injection.R
#
# Guard for the filter/hash VALUE injection (RCE/SQLi) closed alongside the #1
# hash-column RCE. User-supplied filter values and attacker-stored hash values
# are pasted into R source that reaches rlang::parse_exprs() at the caller
# (endpoint-functions.R:64/291/632 filter() runs IN R after collect()), so an
# unescaped quote/backslash is arbitrary code execution.
#
# PURE (no database) — runs on the host:
#   cd api && Rscript --no-init-file -e \
#     "testthat::test_file('tests/testthat/test-unit-filter-value-injection.R')"

library(stringr)
library(dplyr)
library(tidyr)
library(tibble)
library(rlang)
library(jsonlite)

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/filter-parser.R", local = FALSE)
source_api_file("functions/response-helpers.R", local = FALSE)

# ---------------------------------------------------------------------------
# escape_r_string_literal — the core neutralizer
# ---------------------------------------------------------------------------

test_that("escape_r_string_literal neutralizes string-literal breakout", {
  payload <- "a'); system('touch /tmp/pwn'); c('"
  esc <- escape_r_string_literal(payload)
  expr_str <- paste0("hgnc_id %in% c('", esc, "')")
  exprs <- rlang::parse_exprs(expr_str)

  # A successful breakout parses into MULTIPLE top-level expressions (the
  # injected system(...) call). Escaped, it stays a single %in% expression.
  expect_length(exprs, 1)
  expect_true(grepl("%in%", paste(deparse(exprs[[1]]), collapse = " ")))
})

test_that("escape_r_string_literal preserves the value as data (no functional loss)", {
  payload <- "O'Brien-1a"
  esc <- escape_r_string_literal(payload)
  parsed <- rlang::parse_exprs(paste0("x %in% c('", esc, "')"))[[1]]
  expect_equal(eval(parsed[[3]]), payload)
})

test_that("escape_r_string_literal escapes backslash before quote", {
  expect_equal(escape_r_string_literal("a\\b"), "a\\\\b")
  expect_equal(escape_r_string_literal("a'b"), "a\\'b")
})

# ---------------------------------------------------------------------------
# generate_filter_expressions: a value stays inside its string literal
# ---------------------------------------------------------------------------

test_that("a direct-path filter value parses back to exactly the text the client sent", {
  for (value in c(
    "a\\b", "a\\", "\\'", "x\"); system(\"id\"); (\"", "${1}", "{a}", "a\nb", "\\U{41}"
  )) {
    out <- generate_filter_expressions(sprintf("contains(symbol,'%s')", value), allowed_columns = NULL)
    parsed <- rlang::parse_exprs(out)
    expect_length(parsed, 1L)
    expect_identical(parsed[[1]], rlang::call2("filter_text_any", quote(symbol), value), info = value)
  }
})

test_that("no quoting trick turns a filter value into code", {
  for (filter in c(
    "contains(symbol,'x'); system('id'); ('')", "contains(symbol,x'), system('id'), ('y)",
    "contains(symbol,''''), system('id') #)", "contains(symbol,\\'); system('id') #)"
  )) {
    out <- tryCatch(
      generate_filter_expressions(filter, allowed_columns = NULL),
      error_400 = function(e) "TRUE"
    )
    called <- unlist(lapply(rlang::parse_exprs(out), all.names))
    expect_true(all(called %in% c("filter_text_any", "symbol", "c", "&")), info = filter)
  }
})

# ---------------------------------------------------------------------------
# Static guard: the hash-expansion path must validate columns and escape values
# ---------------------------------------------------------------------------

test_that("hash-filter expansion validates columns and escapes stored values", {
  src <- paste(readLines(file.path(get_api_dir(), "functions", "response-helpers.R"),
                         warn = FALSE), collapse = "\n")
  # Stored hash values must be escaped before the paste0(... c('...')).
  expect_true(grepl("escape_r_string_literal", src),
    info = "hash-stored values must be escaped before parse_exprs")
  # Stored hash column names must be validated as bare identifiers.
  expect_true(grepl("validate_query_column\\(hash_col", src),
    info = "hash column names must be validated before building the expression")
  # The raw unescaped paste of as.list(...)[[1]] must be gone.
  expect_false(grepl("str_c\\(as\\.list\\(table_hash_filter_value\\)", src),
    info = "raw stored values must not be pasted into the filter expression")
})
