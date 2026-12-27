# functions/hash-repository.R
#
# Hash domain repository - handles database operations for stored identifier lists.
# Uses db-helpers for parameterized queries and automatic connection cleanup.
#
# Key features:
# - Hash persistence for API response caching
# - Column name validation for security (prevents arbitrary table access)
# - Hash generation happens in endpoint layer (this only handles persistence)
# - All queries use parameterized SQL via db_execute_query/db_execute_statement

library(tibble)
library(logger)

#' Find hash record by hash value
#'
#' Retrieves the stored identifier list for a hash and marks it as used, so
#' that run_table_hash_cleanup() keeps lists that shared links still point to.
#' Every read of `table_hash` has to go through this function or `hash_touch()`.
#'
#' @param hash_value Character SHA-256 hash value
#' @return Tibble with hash_id, hash_256, json_text, target_endpoint.
#'   Returns empty tibble if hash not found.
#'
#' @examples
#' \dontrun{
#' stored <- hash_find_by_value("abc123...")
#' if (nrow(stored) > 0) {
#'   identifiers <- jsonlite::fromJSON(stored$json_text[1])
#' }
#' }
#'
#' @export
hash_find_by_value <- function(hash_value) {
  sql <- "SELECT hash_id, hash_256, json_text, target_endpoint FROM table_hash WHERE hash_256 = ?"
  res <- db_execute_query(sql, list(hash_value))
  if (is.data.frame(res) && nrow(res) > 0) {
    hash_touch(hash_value)
  }
  res
}

#' Mark a hash as used today
#'
#' Pruning works in days, so a hash is stamped at most once a day and ordinary
#' reads stay reads. A failed stamp must not fail the request.
#'
#' @param hash_value Character SHA-256 hash value
#' @return Invisibly NULL.
#' @export
hash_touch <- function(hash_value) {
  tryCatch(
    db_execute_statement(
      paste(
        "UPDATE table_hash SET last_used_at = CURRENT_TIMESTAMP WHERE hash_256 = ?",
        "AND (last_used_at IS NULL OR last_used_at < CURRENT_TIMESTAMP - INTERVAL 1 DAY)"
      ),
      list(hash_value)
    ),
    error = function(e) {
      logger::log_warn("Could not mark hash as used: {conditionMessage(e)}")
    }
  )
  invisible(NULL)
}

#' Check if hash exists
#'
#' Existence check without retrieving the stored list. An existing hash is
#' marked as used: the caller is about to hand out a link to it.
#'
#' @param hash_value Character SHA-256 hash value
#' @return Logical TRUE if hash exists, FALSE otherwise
#'
#' @examples
#' \dontrun{
#' if (hash_exists("abc123...")) {
#'   # Hash already stored
#' }
#' }
#'
#' @export
hash_exists <- function(hash_value) {
  sql <- "SELECT 1 FROM table_hash WHERE hash_256 = ? LIMIT 1"
  found <- nrow(db_execute_query(sql, list(hash_value))) > 0
  if (found) {
    hash_touch(hash_value)
  }
  found
}

#' Create new hash record
#'
#' Stores a hash value with associated JSON text and target endpoint.
#' Used to cache API responses for future retrieval.
#'
#' Note: Hash generation (SHA-256) happens in endpoint layer.
#' This function only handles database persistence.
#'
#' @param hash_value Character SHA-256 hash value
#' @param json_text Character JSON text to cache
#' @param endpoint Character target endpoint name
#'
#' @return Character hash_value (returns the input hash for consistency with existing API pattern)
#'
#' @examples
#' \dontrun{
#' hash_val <- hash_create(
#'   hash_value = "abc123...",
#'   json_text = '{"data": [...]}',
#'   endpoint = "entities"
#' )
#' }
#'
#' @export
hash_create <- function(hash_value, json_text, endpoint) {
  # Validate hash_value is not empty
  if (is.null(hash_value) || is.na(hash_value) || nchar(hash_value) == 0) {
    rlang::abort(
      message = "hash_value cannot be NULL, NA, or empty",
      class = "hash_validation_error"
    )
  }

  # Two requests can store the same new list at the same time; the second one
  # keeps the row and renews it.
  sql <- paste(
    "INSERT INTO table_hash (hash_256, json_text, target_endpoint) VALUES (?, ?, ?)",
    "ON DUPLICATE KEY UPDATE last_used_at = CURRENT_TIMESTAMP"
  )

  db_execute_statement(sql, list(hash_value, json_text, endpoint))

  # Return hash_value for consistency with existing API pattern
  # (existing code expects hash value back, not hash_id)
  hash_value
}

#' Validate column names against whitelist
#'
#' Security check to ensure only allowed column names are used in hash operations.
#' Prevents arbitrary table/column access via hash endpoint.
#'
#' @param column_names Character vector of column names to validate
#' @param allowed_columns Character vector of allowed column names
#'
#' @return Logical TRUE if all columns are valid
#' @throws hash_column_validation_error if any column is not in allowed list
#'
#' @examples
#' \dontrun{
#' hash_validate_columns(
#'   c("entity_id", "hgnc_id"),
#'   c("entity_id", "hgnc_id", "symbol", "disease_ontology_id_version")
#' )
#' # Returns TRUE
#'
#' hash_validate_columns(
#'   c("entity_id", "malicious_column"),
#'   c("entity_id", "hgnc_id")
#' )
#' # Throws error with invalid_columns = "malicious_column"
#' }
#'
#' @export
hash_validate_columns <- function(column_names, allowed_columns) {
  # Find invalid columns (not in allowed list)
  invalid <- setdiff(column_names, allowed_columns)

  if (length(invalid) > 0) {
    rlang::abort(
      message = paste(
        "The submitted column names are not in the allowed allowed_columns list:",
        paste(invalid, collapse = ", ")
      ),
      class = "hash_column_validation_error",
      invalid_columns = invalid
    )
  }

  TRUE
}
