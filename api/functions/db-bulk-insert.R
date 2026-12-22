# functions/db-bulk-insert.R
#### Parameterized multi-row INSERT

# MySQL accepts at most 65,535 placeholders per prepared statement.
DB_BULK_INSERT_MAX_PLACEHOLDERS <- 60000L

#' Insert a data frame with multi-row parameterized INSERT statements
#'
#' One round trip per chunk instead of one per row. All values are bound as
#' parameters; column and table names are quoted identifiers.
#'
#' The caller owns the transaction: this function neither begins nor commits.
#'
#' @param conn A live DBI connection.
#' @param table Target table name.
#' @param data Data frame whose column names are the target columns.
#' @param chunk_size Maximum rows per statement.
#' @param ignore Use `INSERT IGNORE`.
#' @return Number of affected rows.
#' @export
db_bulk_insert <- function(conn, table, data, chunk_size = 500L, ignore = FALSE) {
  if (nrow(data) == 0 || ncol(data) == 0) {
    return(0L)
  }
  # Factors would be bound as their integer codes.
  data <- lapply(data, function(column) if (is.factor(column)) as.character(column) else column)
  n_rows <- length(data[[1]])
  n_cols <- length(data)
  chunk_size <- max(1L, min(as.integer(chunk_size), DB_BULK_INSERT_MAX_PLACEHOLDERS %/% n_cols))

  prefix <- sprintf(
    "INSERT %sINTO %s (%s) VALUES ",
    if (isTRUE(ignore)) "IGNORE " else "",
    as.character(DBI::dbQuoteIdentifier(conn, table)),
    paste(as.character(DBI::dbQuoteIdentifier(conn, names(data))), collapse = ", ")
  )
  row_sql <- paste0("(", paste(rep("?", n_cols), collapse = ", "), ")")

  affected <- 0L
  for (start in seq(1L, n_rows, by = chunk_size)) {
    rows <- start:min(start + chunk_size - 1L, n_rows)
    params <- unlist(
      lapply(rows, function(i) lapply(data, function(column) column[[i]])),
      recursive = FALSE, use.names = FALSE
    )
    affected <- affected + DBI::dbExecute(
      conn,
      paste0(prefix, paste(rep(row_sql, length(rows)), collapse = ", ")),
      params = params
    )
  }
  affected
}
