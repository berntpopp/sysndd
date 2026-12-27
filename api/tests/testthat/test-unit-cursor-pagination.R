# tests/testthat/test-unit-cursor-pagination.R
#
# Cursor and page-size edge cases of the shared list-endpoint pagination.
# PURE (no database).

library(testthat)
suppressPackageStartupMessages({
  library(dplyr)
  library(tibble)
})

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/response-fields-helpers.R", local = FALSE)

rows <- tibble::tibble(entity_id = c(10L, 20L, 30L, 40L, 50L), value = letters[1:5])

test_that("following nextItemID visits every row once and ends", {
  seen <- integer(0)
  cursor <- 0
  for (i in 1:10) {
    page <- generate_cursor_pag_inf(rows, "2", cursor)
    seen <- c(seen, page$data$entity_id)
    if (identical(page$meta$nextItemID, "null")) break
    cursor <- page$meta$nextItemID
  }
  expect_equal(seen, rows$entity_id)
  expect_equal(i, 3)
})

test_that("an unknown cursor is a 400 and does not restart the list", {
  expect_error(generate_cursor_pag_inf(rows, "2", "99"), "Unknown page_after", class = "error_400")
  expect_error(generate_cursor_pag_inf(rows, "2", "abc"), "Unknown page_after", class = "error_400")
  expect_error(generate_cursor_pag_inf(rows, "2", "null"), "Unknown page_after", class = "error_400")
  # Ways to ask for the first page.
  for (first in list(0, "0", "", NULL)) {
    expect_equal(generate_cursor_pag_inf(rows, "2", first)$data$entity_id, c(10L, 20L))
  }
})

test_that("an invalid page size is a 400", {
  for (size in list("abc", "0", 0, "-5", "1.5", "", "99999999999", NA)) {
    expect_error(generate_cursor_pag_inf(rows, size), "page_size", class = "error_400", info = size)
  }
  expect_equal(nrow(generate_cursor_pag_inf(rows, 2)$data), 2L)
  expect_equal(nrow(generate_cursor_pag_inf(rows, "all")$data), 5L)
})

test_that("page 2 links back to page 1", {
  page2 <- generate_cursor_pag_inf(rows, "2", 20)
  expect_equal(page2$meta$prevItemID, 0)
  expect_equal(page2$links$prev, "&page_after=0&page_size=2")
  page3 <- generate_cursor_pag_inf(rows, "2", 40)
  expect_equal(page3$meta$prevItemID, 20L)
  expect_equal(generate_cursor_pag_inf(rows, "2", 0)$meta$prevItemID, "null")
})

test_that("a repeated identifier does not break or repeat the page", {
  repeated <- tibble::tibble(symbol = c("A", "B", "B", "C", NA), n = 1:5)
  page <- generate_cursor_pag_inf(repeated, "1", "B", "symbol")
  expect_equal(page$data$n, 4L)
  expect_equal(generate_cursor_pag_inf(repeated, "1", "C", "symbol")$data$n, 5L)
  # A row without identifier has the cursor "NA"; it ends the list.
  expect_equal(nrow(generate_cursor_pag_inf(repeated, "1", "NA", "symbol")$data), 0L)
})

test_that("an empty table gives one empty page", {
  page <- generate_cursor_pag_inf(rows[0, ], "10")
  expect_equal(nrow(page$data), 0L)
  expect_equal(page$meta$totalPages, 0)
  expect_equal(page$meta$nextItemID, "null")
})

test_that("a cursor whose row left the result opens the page it was on", {
  sort_rows <- function(x) dplyr::arrange(x, value)
  open_page <- function(remaining, cursor, size, sort_fn = sort_rows) {
    cursor <- resolve_page_after(remaining, cursor, "entity_id", rows, sort_fn, size)
    generate_cursor_pag_inf(remaining, size, cursor)
  }
  # 10 20 | 40 50: the row with id 30 used to be at the start of the second page.
  remaining <- rows[rows$entity_id != 30L, ]
  page <- open_page(remaining, "30", "2")
  expect_equal(page$data$entity_id, c(40L, 50L))
  expect_equal(page$meta$currentPage, 2)

  # The table fits on one page: show all of it, not only what follows the place.
  expect_equal(open_page(remaining, "30", "10")$data$entity_id, remaining$entity_id)

  # Behind every remaining row: the last page, which has no next link.
  page <- open_page(rows[1:3, ], "50", "2")
  expect_equal(page$data$entity_id, 30L)
  expect_equal(page$meta$nextItemID, "null")
  expect_equal(open_page(rows[1:2, ], "50", "2")$data$entity_id, c(10L, 20L))

  # In front of every remaining row, and nothing left at all.
  expect_equal(open_page(rows[2:5, ], "10", "2")$data$entity_id, c(20L, 30L))
  expect_equal(nrow(open_page(rows[0, ], "10", "2")$data), 0L)

  # The place depends on the sort order.
  descending <- function(x) dplyr::arrange(x, dplyr::desc(value))
  expect_equal(open_page(descending(rows[rows$entity_id != 20L, ]), "20", "3", descending)$data$entity_id, 10L)
})

test_that("a client that follows next links reaches the end while rows disappear", {
  sort_rows <- function(x) dplyr::arrange(x, value)
  all_rows <- tibble::tibble(entity_id = 1:30, value = sprintf("%02d", 1:30))
  remaining <- all_rows
  cursor <- 0
  for (i in 1:40) {
    cursor <- resolve_page_after(remaining, cursor, "entity_id", all_rows, sort_rows, "4")
    page <- generate_cursor_pag_inf(remaining, "4", cursor)
    cursor <- page$meta$nextItemID
    if (identical(cursor, "null")) break
    # The row the client points at is removed before it asks for the next page.
    remaining <- remaining[remaining$entity_id != cursor, ]
  }
  expect_lt(i, 40)
  expect_equal(utils::tail(page$data$entity_id, 1), 30L)
})

test_that("a cursor that exists nowhere stays invalid", {
  for (cursor in c("99", "10abc")) {
    resolved <- resolve_page_after(rows[1:2, ], cursor, "entity_id", rows, identity, "10")
    expect_error(generate_cursor_pag_inf(rows[1:2, ], "10", resolved), class = "error_400")
  }
  # The database may match loosely; that is not a known cursor.
  loose <- tibble::tibble(symbol = "MECP2")
  source <- structure(list(), class = "loose_source")
  registerS3method("filter", "loose_source", function(.data, ...) loose, envir = asNamespace("dplyr"))
  expect_equal(resolve_page_after(loose[0, ], "mecp2", "symbol", source, identity, "10"), "mecp2")
})

test_that("the source is not read for a cursor that is still in the result", {
  unread <- function() stop("source was read")
  expect_equal(resolve_page_after(rows, "20", "entity_id", unread(), identity, "2"), "20")
  expect_equal(resolve_page_after(rows, 0, "entity_id", unread(), identity, "2"), 0)
})

test_that("field specs list the distinct values of the requested columns in order", {
  data <- tibble::tibble(
    entity_id = 1:12, few = rep(c("b", "a", NA), 4), two = rep(c("x", "y"), 6), unused = strrep("z", 1:12)
  )
  spec <- generate_tibble_fspec(data, "two,few,entity_id,missing")$fspec
  expect_equal(spec$key, c("two", "few", "entity_id"))
  expect_equal(spec$count, c(2L, 3L, 12L))
  expect_equal(spec$selectOptions[[2]], c("a", "b", NA))
  expect_equal(spec$selectOptions[[3]], "null")
  expect_equal(spec$filterable, c(FALSE, FALSE, TRUE))
  expect_equal(spec$selectable, c(TRUE, FALSE, FALSE))
  expect_equal(nrow(generate_tibble_fspec(data[0, ], "two,few")$fspec), 0L)
  expect_equal(utils::tail(generate_tibble_fspec(data, "two,details")$fspec$key, 1), "details")
})
