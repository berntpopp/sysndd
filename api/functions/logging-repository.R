# functions/logging-repository.R
#
# Database repository for logging table operations: one page of filtered log
# entries, with cursor-based pagination done in SQL.
#
# The pure SQL-construction layer (column whitelists, validate_logging_column,
# validate_sort_direction, build_logging_where_clause, build_logging_order_clause,
# parse_logging_filter) lives in logging-query-builders.R.
#
# The table grows by one row per request, so no page may load the matching rows
# into R: every query below returns one page, one row or one count.
#
# Security model:
# - Column names cannot use parameterized queries (? placeholders)
# - All column names are validated against a whitelist before SQL construction
# - All filter VALUES use parameterized queries (? placeholders)
# - This two-layer approach prevents SQL injection via both columns and values

#' Get one page of filtered log entries
#'
#' The cursor (`page_after`) is the id of the last row of the previous page, as
#' in `generate_cursor_pag_inf()`, whose links/meta shape is kept.
#'
#' @param filters Named list of filter criteria (from parse_logging_filter)
#' @param sort_column Character, column to sort by. Default: "id"
#' @param sort_direction Character, ASC or DESC. Default: "DESC"
#' @param page_size Rows per page (at most 500), or "all" for one page of up to
#'   EXPORT_MAX_ROWS rows, used by the export.
#' @param page_after Id of the row after which the page starts; 0 for the first
#'   page. A row that no longer exists also gives the first page.
#'
#' @return Cursor pagination list with links, meta, and data
#' @export
get_logs_page <- function(
  filters = list(),
  sort_column = "id",
  sort_direction = "DESC",
  page_size = 10L,
  page_after = 0L
) {
  validate_logging_column(sort_column, LOGGING_ALLOWED_SORT_COLUMNS, "sort")
  sort_direction <- validate_sort_direction(sort_direction)
  reverse_direction <- if (sort_direction == "ASC") "DESC" else "ASC"
  order_clause <- build_logging_order_clause(sort_column, sort_direction)
  reverse_order_clause <- build_logging_order_clause(sort_column, reverse_direction)
  where <- build_logging_where_clause(filters)

  total_items <- .logs_count("logging", where$clause, where$params)

  if (identical(tolower(as.character(page_size)), "all")) {
    max_export <- if (exists("EXPORT_MAX_ROWS")) EXPORT_MAX_ROWS else 10000L
    page_size <- max(min(total_items, as.integer(max_export)), 1L)
    page_after <- 0L
  } else {
    page_size <- suppressWarnings(as.integer(page_size))
    page_size <- if (is.na(page_size) || page_size < 1L) 10L else min(page_size, 500L)
  }
  total_pages <- as.integer(ceiling(total_items / page_size))

  # Rows up to and including the cursor row; the page starts after them.
  page_after <- suppressWarnings(as.integer(page_after))
  cursor <- NULL
  rows_before_page <- 0L
  if (!is.na(page_after) && page_after > 0L) {
    cursor <- .logs_cursor(sort_column, page_after)
  }
  if (!is.null(cursor)) {
    rows_after_cursor <- .logs_count(
      cursor$from,
      paste(where$clause, "AND", cursor$after(sort_direction)),
      c(cursor$from_params, where$params, cursor$params)
    )
    rows_before_page <- total_items - rows_after_cursor
  } else {
    page_after <- 0L
  }

  page_data <- if (is.null(cursor)) {
    .logs_rows("logging", where$clause, order_clause, c(where$params, list(page_size)))
  } else {
    .logs_rows(
      cursor$from,
      paste(where$clause, "AND", cursor$after(sort_direction)),
      order_clause,
      c(cursor$from_params, where$params, cursor$params, list(page_size))
    )
  }

  # The previous page starts after the row `page_size` places before the cursor.
  prev_id <- if (rows_before_page > page_size) {
    .logs_id_at(
      cursor$from,
      paste(where$clause, "AND", cursor$after(reverse_direction)),
      reverse_order_clause,
      c(cursor$from_params, where$params, cursor$params, list(page_size - 1L))
    )
  }
  next_id <- if (rows_before_page + page_size < total_items && nrow(page_data) > 0L) {
    page_data$id[[nrow(page_data)]]
  }
  # Counted from the end, so the database skips at most one page of rows.
  last_id <- if (total_pages > 1L) {
    .logs_id_at(
      "logging", where$clause, reverse_order_clause,
      c(where$params, list(total_items - page_size * (total_pages - 1L)))
    )
  }

  link <- function(id) {
    if (is.null(id)) "null" else paste0("&page_after=", id, "&page_size=", page_size)
  }
  list(
    links = tibble::tibble(
      prev = link(prev_id),
      self = link(page_after),
      `next` = link(next_id),
      last = link(last_id)
    ),
    meta = tibble::tibble(
      perPage = page_size,
      currentPage = as.integer(rows_before_page %/% page_size) + 1L,
      totalPages = total_pages,
      prevItemID = prev_id %||% "null",
      currentItemID = page_after,
      nextItemID = next_id %||% "null",
      lastItemID = last_id %||% "null",
      totalItems = total_items
    ),
    data = page_data
  )
}

# How to select the rows on one side of the cursor row. `id` needs no lookup.
# Every other sort column is not unique and may be NULL, so rows are compared by
# value and then by id, in MySQL's own order (NULL sorts lowest). The value stays
# in the database: a FLOAT sent back as a parameter would not compare equal.
.logs_cursor <- function(sort_column, page_after) {
  if (sort_column == "id") {
    return(list(
      from = "logging",
      from_params = list(),
      params = list(page_after),
      after = function(direction) if (direction == "ASC") "id > ?" else "id < ?"
    ))
  }

  exists_row <- db_execute_query("SELECT id FROM logging WHERE id = ?", list(page_after))
  if (nrow(exists_row) == 0L) {
    return(NULL)
  }
  list(
    from = sprintf(
      "logging CROSS JOIN (SELECT %s AS cursor_value FROM logging WHERE id = ?) AS cursor_row",
      sort_column
    ),
    from_params = list(page_after),
    params = list(page_after),
    after = function(direction) {
      sprintf(
        if (direction == "ASC") {
          "(%1$s > cursor_value OR (cursor_value IS NULL AND %1$s IS NOT NULL) OR (%1$s <=> cursor_value AND id > ?))"
        } else {
          "(%1$s < cursor_value OR (cursor_value IS NOT NULL AND %1$s IS NULL) OR (%1$s <=> cursor_value AND id < ?))"
        },
        sort_column
      )
    }
  )
}

.logs_count <- function(from, clause, params) {
  result <- db_execute_query(
    paste("SELECT COUNT(*) AS total FROM", from, "WHERE", clause),
    params
  )
  as.integer(result$total[[1]] %||% 0L)
}

.logs_rows <- function(from, clause, order_clause, params) {
  tibble::as_tibble(db_execute_query(
    paste(
      "SELECT id, timestamp, address, agent, host, request_method, path,",
      "query, post, status, duration, file, modified",
      "FROM", from, "WHERE", clause, order_clause, "LIMIT ?"
    ),
    params
  ))
}

.logs_id_at <- function(from, clause, order_clause, params) {
  result <- db_execute_query(
    paste("SELECT id FROM", from, "WHERE", clause, order_clause, "LIMIT 1 OFFSET ?"),
    params
  )
  if (nrow(result) > 0L) result$id[[1]]
}
