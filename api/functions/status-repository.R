# functions/status-repository.R
#
# Repository for status domain database operations.
# Status tracks entity categorization and approval state.
#
# Key responsibilities:
# - Create status records and update pending drafts with validation
# - Approve/dismiss status records (functions/curation-approval.R)
#
# Dependencies: db-helpers.R (db_execute_query, db_execute_statement)

library(DBI)
library(dplyr)
library(tibble)
library(rlang)
library(logger)

#' Create a new status record
#'
#' @param status_data Tibble or list with status fields:
#'   - entity_id (required)
#'   - category_id (required)
#'   - status_user_id (required)
#'   - problematic (optional, default 0)
#'   - is_active (optional integer 0/1; omit to use DB default of 0)
#'   - status_approved (optional integer 0/1; omit to use DB default of 0)
#'   - approving_user_id (optional integer; omit to use DB default)
#'   - comment (optional character; omit to use DB default)
#'
#' @return Integer status_id of newly created record
#'
#' @details
#' - Validates that entity_id, category_id, and status_user_id are provided
#' - Removes status_id if accidentally provided (for POST requests)
#' - Optional approval-state columns (is_active, status_approved, approving_user_id,
#'   comment) are included in the INSERT only when explicitly present and non-NA.
#'   Absent or NA-valued keys cause DB defaults to apply (back-compat with
#'   svc_entity_create_full which sets approval state via a separate UPDATE).
#' - Returns the LAST_INSERT_ID() from the database
#'
#' @examples
#' \dontrun{
#' status_id <- status_create(tibble(
#'   entity_id = 5,
#'   category_id = 2,
#'   status_user_id = 3,
#'   problematic = 0
#' ))
#' }
#'
#' @export
status_create <- function(status_data, conn = NULL) {
  # Convert to tibble if list (compact NULLs first — JSON nulls become R NULL)
  if (is.list(status_data) && !inherits(status_data, "data.frame")) {
    status_data <- tibble::as_tibble(purrr::compact(status_data))
  }

  # Validate required fields
  if (!"entity_id" %in% colnames(status_data)) {
    rlang::abort(
      "entity_id is required",
      class = c("status_validation_error", "validation_error")
    )
  }

  if (!"category_id" %in% colnames(status_data)) {
    rlang::abort(
      "category_id is required",
      class = c("status_validation_error", "validation_error")
    )
  }

  if (!"status_user_id" %in% colnames(status_data)) {
    rlang::abort(
      "status_user_id is required",
      class = c("status_validation_error", "validation_error")
    )
  }

  # Remove status_id if accidentally provided (for POST requests)
  if ("status_id" %in% colnames(status_data)) {
    status_data <- status_data %>% dplyr::select(-status_id)
  }

  # Extract values for insert
  entity_id <- status_data$entity_id[1]
  category_id <- status_data$category_id[1]
  status_user_id <- status_data$status_user_id[1]
  problematic <- if ("problematic" %in% colnames(status_data)) status_data$problematic[1] else 0

  cols <- c("entity_id", "category_id", "status_user_id", "problematic")
  vals <- list(entity_id, category_id, status_user_id, problematic)

  # Optional approval-state columns: include only when explicitly provided.
  # Fixes #318: rename flow lost approval state because old INSERT hardcoded
  # only the four columns above and let DB defaults of 0 apply.
  optional <- c("is_active", "status_approved", "approving_user_id", "comment")
  for (col in optional) {
    if (col %in% colnames(status_data)) {
      if (length(status_data[[col]]) != 1) {
        rlang::abort(
          message = sprintf("status_create: optional column '%s' must be a scalar, got length %d",
                            col, length(status_data[[col]])),
          class = c("status_validation_error", "validation_error")
        )
      }
      val <- status_data[[col]][1]
      if (!is.na(val)) {
        cols <- c(cols, col)
        vals <- c(vals, list(val))
      }
    }
  }

  placeholders <- paste(rep("?", length(cols)), collapse = ", ")
  sql <- sprintf("INSERT INTO ndd_entity_status (%s) VALUES (%s)",
                 paste(cols, collapse = ", "), placeholders)

  # Insert record
  db_execute_statement(sql, vals, conn = conn)

  # Get the last insert ID
  id_result <- db_execute_query("SELECT LAST_INSERT_ID() as status_id", conn = conn)
  status_id <- id_result$status_id[1]

  log_debug("Created status {status_id} for entity {entity_id}")

  return(status_id)
}

#' Update a pending status draft
#'
#' Writes category, removal flag and/or comment and returns the draft to the
#' pending queue (`status_approved = 0`, no deciding user), so an edited draft
#' that a Curator dismissed earlier is decided on again.
#'
#' Only for drafts: an approved status is never edited in place, see
#' curation_resolve_target(). The author (`status_user_id`) never changes.
#'
#' @param status_id Integer status ID to update
#' @param updates Named list with `category_id`, `problematic` and/or `comment`.
#'   NULL values are ignored. Any other column is refused: the SET clause is
#'   built from these names, and approval state belongs to status_approve().
#' @param conn Open transaction connection, or NULL to use the pool.
#'
#' @return Integer count of affected rows
#'
#' @examples
#' \dontrun{
#' rows <- status_update(42, list(category_id = 3, comment = "New evidence"))
#' }
#'
#' @export
status_update <- function(status_id, updates, conn = NULL) {
  updates <- purrr::compact(as.list(updates))
  if (length(updates) == 0) {
    rlang::abort(
      "No valid fields to update",
      class = c("status_validation_error", "validation_error")
    )
  }

  allowed_status_cols <- c("category_id", "problematic", "comment")
  bad_cols <- setdiff(names(updates), allowed_status_cols)
  if (length(bad_cols) > 0) {
    stop_for_bad_request(paste("Disallowed status field(s):", paste(bad_cols, collapse = ", ")))
  }

  updates <- lapply(updates, function(v) if (is.logical(v)) as.integer(v) else v)

  db_execute_statement(
    paste0(
      "UPDATE ndd_entity_status SET ", paste0(names(updates), " = ?", collapse = ", "),
      ", status_approved = 0, approving_user_id = NULL WHERE status_id = ?"
    ),
    c(unname(updates), list(status_id)),
    conn = conn
  )
}

#' Approve or dismiss status records
#'
#' Approving makes a status the entity's one live status (`is_active = 1`,
#' `status_approved = 1`) and dismisses the entity's other pending statuses.
#' Dismissing only records who decided. See functions/curation-approval.R.
#'
#' @param status_ids Integer or integer vector of status IDs. When approving, at
#'   most one per entity.
#' @param approving_user_id Integer user ID of the deciding user
#' @param approved Logical, TRUE to approve, FALSE to dismiss (default: TRUE)
#' @param conn Open transaction connection, or NULL to run in an own transaction
#'
#' @return Vector of status_ids that were processed
#'
#' @examples
#' \dontrun{
#' status_approve(42, approving_user_id = 7)
#' status_approve(42, approving_user_id = 7, approved = FALSE)
#' }
#'
#' @export
status_approve <- function(status_ids, approving_user_id, approved = TRUE, conn = NULL) {
  curation_decide_rows("status", status_ids, approving_user_id, approved, conn = conn)
}
