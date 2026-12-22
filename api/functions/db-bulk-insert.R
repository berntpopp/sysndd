# functions/db-bulk-insert.R
#### Parameterized INSERT of a data frame

#' Insert a data frame through one prepared INSERT statement
#'
#' The driver binds the columns as vectors and runs the statement per row in
#' compiled code. That beats multi-row VALUES lists, for which every cell becomes
#' an R object and a separate placeholder. Unlike `DBI::dbAppendTable()`, it can
#' ignore rows that violate a key.
#'
#' The caller owns the transaction: this function neither begins nor commits.
#'
#' @param conn A live DBI connection.
#' @param table Target table name.
#' @param data Data frame whose column names are the target columns.
#' @param ignore Use `INSERT IGNORE`.
#' @return Number of affected rows.
#' @export
db_bulk_insert <- function(conn, table, data, ignore = FALSE) {
  if (nrow(data) == 0 || ncol(data) == 0) {
    return(0L)
  }
  statement <- sprintf(
    "INSERT %sINTO %s (%s) VALUES (%s)",
    if (isTRUE(ignore)) "IGNORE " else "",
    as.character(DBI::dbQuoteIdentifier(conn, table)),
    paste(as.character(DBI::dbQuoteIdentifier(conn, names(data))), collapse = ", "),
    paste(rep("?", ncol(data)), collapse = ", ")
  )
  # Factors would be bound as their integer codes.
  params <- lapply(data, function(column) if (is.factor(column)) as.character(column) else column)
  as.integer(DBI::dbExecute(conn, statement, params = unname(params)))
}
