# functions/user-repository.R
#
# User domain repository - handles database operations for user management and authentication.
# Uses db-helpers for parameterized queries and automatic connection cleanup.
#
# Key features:
# - All queries use parameterized SQL via db_execute_statement
# - Password operations isolated with clear security warnings

library(tibble)
library(logger)

#' Refuse fields that user_update() must not write
#'
#' SECURITY (#4): the SET clause is built from the caller-supplied field names,
#' so restrict them to writable `user` columns before interpolation. Rejects
#' SQL-identifier injection AND mass-assignment of non-updatable columns.
#' (PK user_id, password/user_password_hash, and created_at are excluded.)
#'
#' @param updates Named list of fields.
#' @return invisible(TRUE), or raises stop_for_bad_request (400).
#' @export
assert_user_update_fields <- function(updates) {
  allowed_user_cols <- c(
    "user_name", "email", "orcid", "abbreviation", "first_name", "family_name",
    "user_role", "comment", "terms_agreed", "approved", "rereview_request",
    "password_reset_date"
  )
  field_names <- names(updates)
  bad <- setdiff(field_names, allowed_user_cols)
  if (length(bad) > 0) {
    stop_for_bad_request(paste("Disallowed user field(s):", paste(bad, collapse = ", ")))
  }
  for (f in field_names) validate_query_column(f, allowed_user_cols)
  invisible(TRUE)
}

#' Update user (non-password fields)
#'
#' Updates user fields dynamically based on provided updates.
#' Password updates are NOT allowed here - use user_update_password instead.
#'
#' @param user_id Integer user ID
#' @param updates Named list of fields to update (e.g., list(user_name = "New Name", user_role = "Curator"))
#'   Valid fields: see assert_user_update_fields(). An empty `orcid` is stored as NULL.
#'   NOTE: user_password_hash is ignored if present (use user_update_password)
#'
#' @return Integer count of affected rows (1 if updated, 0 if user not found)
#'
#' @examples
#' \dontrun{
#' # Update role
#' rows <- user_update(5, list(user_role = "Curator"))
#'
#' # Update multiple fields
#' rows <- user_update(5, list(user_name = "New Name", approved = 1))
#' }
#'
#' @export
user_update <- function(user_id, updates, conn = NULL) {
  # Remove password fields if present (force use of user_update_password)
  updates$user_password_hash <- NULL
  updates$password <- NULL

  # Handle empty updates
  if (length(updates) == 0) {
    log_warn("user_update called with no valid fields to update for user_id: {user_id}")
    return(0L)
  }

  # `orcid` is UNIQUE: NULL may repeat across accounts, '' may not. A cleared
  # field therefore has to be stored as NULL.
  if ("orcid" %in% names(updates) && !isTRUE(nzchar(trimws(updates$orcid)))) {
    updates$orcid <- NA_character_
  }

  assert_user_update_fields(updates)
  field_names <- names(updates)

  # Build SET clause dynamically
  set_clause <- paste(paste0(field_names, " = ?"), collapse = ", ")

  # SECURITY (#535 P0-2): a privilege/state change must atomically revoke the
  # user's outstanding refresh capability. Fold the session-epoch increment into
  # the SAME statement (a fixed literal, no placeholder, not caller-supplied) so
  # a concurrent refresh reads either the whole old row or the whole new row.
  if (any(c("user_role", "approved") %in% field_names)) {
    set_clause <- paste0(set_clause, ", session_epoch = session_epoch + 1")
  }

  sql <- paste0("UPDATE user SET ", set_clause, " WHERE user_id = ?")

  # Parameters: field values + user_id
  params <- c(unname(updates), user_id)

  db_execute_statement(sql, as.list(params), conn = conn)
}

#' Update user password
#'
#' SECURITY WARNING: Never log the password_hash parameter.
#'
#' Dedicated function for password updates. Password must be hashed
#' before calling this function (use hash_password from core/security.R).
#'
#' @param user_id Integer user ID
#' @param password_hash Character hashed password (never plaintext)
#'
#' @return Integer count of affected rows (1 if updated, 0 if user not found)
#'
#' @examples
#' \dontrun{
#' # Hash password first, then update
#' new_hash <- hash_password("new_secure_password")
#' rows <- user_update_password(5, new_hash)
#' }
#'
#' @export
user_update_password <- function(user_id, password_hash, conn = NULL) {
  # Parameter sanitization in db_execute_statement will redact the hash (>50 chars)
  # #535 P0-2: a password change atomically revokes outstanding refresh capability
  # (session_epoch bump folded into the same statement).
  sql <- "UPDATE user SET password = ?, session_epoch = session_epoch + 1 WHERE user_id = ?"

  db_execute_statement(sql, list(password_hash, user_id), conn = conn)
}

#' Explain a duplicate-key error on the `user` table
#'
#' `user_name`, `email` and `orcid` are UNIQUE. Database errors reach callers
#' wrapped by db_execute_statement() and db_with_transaction(), which keep the
#' MySQL text but not a usable class, so the text is what can be matched.
#'
#' @param message Error message.
#' @return A sentence for the client, or NULL when this is not a duplicate-key
#'   error on one of these columns.
#' @export
user_duplicate_message <- function(message) {
  key <- regmatches(message, regexec("Duplicate entry .* for key '([^']+)'", message))[[1]][2]
  if (is.na(key)) {
    return(NULL)
  }
  switch(sub("^user\\.", "", key),
    user_name = "This user name is already in use by another account.",
    email = "Email address is already in use by another account.",
    orcid = "This ORCID is already in use by another account.",
    NULL
  )
}
