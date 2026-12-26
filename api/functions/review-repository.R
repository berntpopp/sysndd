# functions/review-repository.R
#
# Review domain repository - database operations for the ndd_entity_review table.
# All functions use parameterized queries via db-helpers.R for SQL injection prevention.
#
# Functions:
# - review_find_by_entity: Find all reviews for entity
# - review_create: Create new review
# - review_update: Update a pending review draft (resets its decision)
# - review_approve: Approve/dismiss reviews (functions/curation-approval.R)
#
# Values are always bound as parameters. Never escape quotes in them: the
# escape would be stored as part of the text.

library(tibble)
library(dplyr)
library(rlang)

#' Lazy tbl of PRIMARY + APPROVED reviews only — the single public-read gate.
#' Every public/anonymous review-derived read MUST source rows through this so
#' the `is_primary = 1 AND review_approved = 1` predicate cannot drift (#3).
#' Mirrors the MCP repo / SEO service / snapshot builder.
#'
#' @param pool Database connection pool.
#' @param cols Optional character vector of columns to select.
#' @return A lazy dbplyr tbl (not yet collected).
#'
#' @export
primary_approved_reviews <- function(pool, cols = NULL) {
  out <- pool %>%
    dplyr::tbl("ndd_entity_review") %>%
    dplyr::filter(is_primary == 1 & review_approved == 1)
  if (!is.null(cols)) out <- out %>% dplyr::select(dplyr::all_of(cols))
  out
}

#' Find all reviews for entity
#'
#' Returns reviews ordered by review_id DESC (newest first).
#'
#' @param entity_id Integer entity ID
#' @return Tibble with 0 or more rows
#'
#' @examples
#' \dontrun{
#' reviews <- review_find_by_entity(10)
#' }
#'
#' @export
review_find_by_entity <- function(entity_id) {
  # nolint start: line_length_linter
  sql <- "SELECT review_id, entity_id, synopsis, is_primary, review_approved, approving_user_id FROM ndd_entity_review WHERE entity_id = ? ORDER BY review_id DESC"
  # nolint end

  db_execute_query(sql, list(entity_id))
}

#' Create new review
#'
#' Validates required fields and creates a new review record. The synopsis is
#' stored exactly as given.
#'
#' @param review_data List or data frame with review fields:
#'   - entity_id (required)
#'   - synopsis (required, can be NA)
#'   - review_user_id (required)
#'   - is_primary (optional integer 0/1; omit to use DB default)
#'   - review_approved (optional integer 0/1; omit to use DB default)
#'   - approving_user_id (optional integer; omit to use DB default)
#'   - comment (optional character; omit to use DB default)
#'
#' @return Integer review_id of the newly created review
#'
#' @examples
#' \dontrun{
#' review_id <- review_create(list(
#'   entity_id = 10,
#'   synopsis = "This gene is associated with..."
#' ))
#'
#' # Synopsis can be NA
#' review_id <- review_create(list(
#'   entity_id = 10,
#'   synopsis = NA
#' ))
#' }
#'
#' @export
review_create <- function(review_data, conn = NULL) {
  # Convert to list if tibble/data.frame
  if (is.data.frame(review_data)) {
    review_data <- as.list(review_data[1, ])
  }

  # Validate entity_id
  if (is.null(review_data$entity_id) || is.na(review_data$entity_id)) {
    rlang::abort(
      message = "entity_id is required",
      class = c("review_validation_error", "validation_error"),
      missing_fields = "entity_id"
    )
  }

  # Validate review_user_id (required by database schema - NOT NULL without default)
  if (is.null(review_data$review_user_id) || is.na(review_data$review_user_id)) {
    rlang::abort(
      message = "review_user_id is required",
      class = c("review_validation_error", "validation_error"),
      missing_fields = "review_user_id"
    )
  }

  synopsis <- if (is.null(review_data$synopsis)) NA_character_ else review_data$synopsis

  # Always-present columns
  cols <- c("entity_id", "synopsis", "review_user_id")
  vals <- list(review_data$entity_id, synopsis, review_data$review_user_id)

  # Optional approval-state columns: include only when explicitly provided.
  # Fixes #318: rename flow lost approval state because old INSERT hardcoded
  # only the three required columns and let defaults apply.
  optional <- c("is_primary", "review_approved", "approving_user_id", "comment")
  for (col in optional) {
    val <- review_data[[col]]
    if (!is.null(val) && !(length(val) == 1 && is.na(val))) {
      if (length(val) != 1) {
        rlang::abort(
          message = sprintf("review_create: optional column '%s' must be a scalar, got length %d", col, length(val)),
          class = c("review_validation_error", "validation_error")
        )
      }
      cols <- c(cols, col)
      vals <- c(vals, list(val))
    }
  }

  placeholders <- paste(rep("?", length(cols)), collapse = ", ")
  sql <- sprintf("INSERT INTO ndd_entity_review (%s) VALUES (%s)",
                 paste(cols, collapse = ", "), placeholders)

  db_execute_statement(sql, vals, conn = conn)

  # Get last insert ID
  result <- db_execute_query("SELECT LAST_INSERT_ID() as review_id", conn = conn)

  return(as.integer(result$review_id[1]))
}

#' Update a pending review draft
#'
#' Writes synopsis and/or comment and returns the draft to the pending queue
#' (`review_approved = 0`, no deciding user), so an edited draft that a Curator
#' dismissed earlier is decided on again.
#'
#' Only for drafts: an approved review is never edited in place, see
#' curation_resolve_target(). The author (`review_user_id`) never changes.
#'
#' @param review_id Integer review ID to update
#' @param updates Named list with `synopsis` and/or `comment`. NULL values are
#'   ignored. Any other column is refused: the SET clause is built from these
#'   names.
#' @param conn Open transaction connection, or NULL to use the pool.
#'
#' @return Integer count of affected rows
#'
#' @examples
#' \dontrun{
#' review_update(5, list(synopsis = "Updated synopsis text"))
#' }
#'
#' @export
review_update <- function(review_id, updates, conn = NULL) {
  updates <- purrr::compact(updates)
  if (length(updates) == 0) {
    rlang::abort(
      message = "No valid fields to update",
      class = c("review_validation_error", "validation_error")
    )
  }

  allowed_review_cols <- c("synopsis", "comment")
  bad_cols <- setdiff(names(updates), allowed_review_cols)
  if (length(bad_cols) > 0) {
    stop_for_bad_request(paste("Disallowed review field(s):", paste(bad_cols, collapse = ", ")))
  }
  for (f in names(updates)) validate_query_column(f, allowed_review_cols)

  db_execute_statement(
    paste0(
      "UPDATE ndd_entity_review SET ", paste0(names(updates), " = ?", collapse = ", "),
      ", review_approved = 0, approving_user_id = NULL WHERE review_id = ?"
    ),
    c(unname(as.list(updates)), list(review_id)),
    conn = conn
  )
}

#' Approve or dismiss reviews
#'
#' Approving makes a review the entity's one live review (`is_primary = 1`,
#' `review_approved = 1`) and dismisses the entity's other pending reviews.
#' Dismissing only records who decided. See functions/curation-approval.R.
#'
#' @param review_ids Integer or integer vector of review IDs. When approving, at
#'   most one per entity.
#' @param approving_user_id Integer user ID of the deciding user
#' @param approved Logical - TRUE to approve, FALSE to dismiss
#' @param conn Open transaction connection, or NULL to run in an own transaction
#'
#' @return Integer vector of affected review_ids
#'
#' @examples
#' \dontrun{
#' review_approve(5, approving_user_id = 10, approved = TRUE)
#' review_approve(5, approving_user_id = 10, approved = FALSE)
#' }
#'
#' @export
review_approve <- function(review_ids, approving_user_id, approved = TRUE, conn = NULL) {
  curation_decide_rows("review", review_ids, approving_user_id, approved, conn = conn)
}
