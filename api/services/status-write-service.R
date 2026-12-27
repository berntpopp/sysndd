# services/status-write-service.R
#
# Create or update an entity status (`POST /api/status/create`,
# `PUT /api/status/update`).
#
# The status, the re-review link and an optional direct approval are written in
# ONE transaction. A PUT never changes an approved status:
# curation_resolve_target() (functions/curation-write-target.R) turns it into a
# new pending status and keeps updating pending drafts in place.

#' Project a raw status request body to the columns a save may write
#'
#' The body also carries display fields (`status_user_name`, `status_date`, ...),
#' which are ignored. Approval state (`is_active`, `status_approved`,
#' `approving_user_id`) must never be read from a body: status_create() INSERTs
#' those columns when they are present, because entity rename needs that, so a
#' Reviewer could otherwise publish a status without a Curator. Do not add a
#' column here without an authorization story for it.
#'
#' Only keys actually PRESENT are returned, and a JSON `null` counts as absent.
#'
#' @param status_data Raw status request body (named list).
#' @return Named list with the present, writable columns.
#' @keywords internal
status_write_fields <- function(status_data) {
  purrr::compact(status_data[
    intersect(c("category_id", "problematic", "comment"), names(status_data))
  ])
}

#' Validate a status body before any transaction is opened
#'
#' @param method "POST" or "PUT".
#' @param status_data Raw status request body.
#' @param db Pool or DBI connection.
#' @return list(method, entity_id, status_id, fields)
#' @keywords internal
status_write_prepare <- function(method, status_data, db) {
  method <- toupper(as.character(method))
  if (!method %in% c("POST", "PUT")) {
    stop_for_bad_request("Status write method must be POST or PUT.")
  }
  # A one-element JSON array of objects arrives as a one-row data frame.
  if (is.data.frame(status_data)) {
    status_data <- as.list(status_data[1L, , drop = FALSE])
  }
  if (!is.list(status_data)) {
    stop_for_bad_request("status_json must be a JSON object.")
  }

  whole_number <- function(field, required) {
    value <- status_data[[field]]
    if (is.null(value) || (length(value) == 1L && is.na(value))) {
      if (required) stop_for_bad_request(paste0(field, " is required."))
      return(NULL)
    }
    number <- if (is.atomic(value) && length(value) == 1L) suppressWarnings(as.integer(value)) else NA
    if (is.na(number)) stop_for_bad_request(paste0(field, " must be an integer."))
    number
  }

  creating <- identical(method, "POST")
  fields <- status_write_fields(status_data)
  if (any(lengths(fields) != 1L)) {
    stop_for_bad_request("category_id, problematic and comment must be single values.")
  }
  fields$category_id <- whole_number("category_id", required = creating)
  if (length(fields) == 0L) {
    stop_for_bad_request("Send at least one of category_id, problematic or comment.")
  }
  if (!is.null(fields$category_id)) {
    review_write_validate_lookup_ids(
      fields$category_id, "ndd_entity_status_categories_list", "category_id", db
    )
  }

  status_id <- if (!creating) whole_number("status_id", required = TRUE)
  entity_id <- whole_number("entity_id", required = creating)
  if (creating) {
    review_write_validate_lookup_ids(entity_id, "ndd_entity", "entity_id", db)
  } else {
    # The edit form may omit entity_id; the stored row is authoritative.
    owner <- curation_rows_owner("status", status_id, conn = db)$entity_id
    if (!is.null(entity_id) && !identical(entity_id, owner)) {
      stop_for_bad_request("status_id does not belong to entity_id.")
    }
    entity_id <- owner
  }

  list(method = method, entity_id = entity_id, status_id = status_id, fields = fields)
}

#' Write one prepared status on an open transaction
#'
#' @return list(status_id, message)
#' @keywords internal
status_write_mutate <- function(prepared, txn_conn, re_review, direct_approval,
                                user_id, user_role, re_review_entity_id) {
  entity_id <- prepared$entity_id
  # First statement of the transaction, see curation_lock_entities().
  curation_lock_entities(entity_id, txn_conn)

  link <- if (isTRUE(re_review)) {
    re_review_find_link(
      "status", entity_id, prepared$status_id, user_id, user_role, txn_conn,
      re_review_entity_id = re_review_entity_id
    )
  }
  create_row <- function(fields) {
    status_create(c(list(entity_id = entity_id, status_user_id = user_id), fields), conn = txn_conn)
  }

  if (identical(prepared$method, "POST")) {
    curation_require_may_create(link, user_role)
    status_id <- create_row(prepared$fields)
    message <- "OK. Status created."
  } else {
    target <- curation_resolve_target(
      "status", entity_id, prepared$status_id, link, user_id, user_role, txn_conn
    )
    if (identical(target$action, "fork")) {
      # Fields the client left out keep their approved value in the new draft.
      inherited <- as.list(target$row[1L, c("category_id", "problematic", "comment")])
      status_id <- create_row(utils::modifyList(inherited, prepared$fields))
      message <- "OK. Status saved as a new draft; the approved status is unchanged."
    } else {
      status_id <- target$row_id
      status_update(status_id, prepared$fields, conn = txn_conn)
      message <- "OK. Status updated."
    }
  }
  status_id <- as.integer(status_id)

  if (!is.null(link)) {
    re_review_link_saved_row("status", link$re_review_entity_id, status_id, txn_conn)
  }
  if (isTRUE(direct_approval)) {
    status_approve(status_id, user_id, approved = TRUE, conn = txn_conn)
    message <- paste(message, "Status approved.")
  }

  list(status_id = status_id, message = message)
}

#' Create or update an entity status
#'
#' @param method "POST" creates a status. "PUT" updates the pending draft
#'   `status_data$status_id`; when that status is approved, the edit is stored as
#'   a new pending status instead.
#' @param status_data Raw request body; only category_id, problematic and comment
#'   (plus entity_id and status_id to address the row) are used.
#' @param user_id Integer id of the authenticated user.
#' @param user_role Role of the authenticated user. NULL gets the Reviewer rules.
#' @param db Pool or DBI connection.
#' @param re_review TRUE links the saved draft to the caller's open re-review row.
#' @param re_review_entity_id Optional id of that row; without it the entity's
#'   open row is used.
#' @param direct_approval TRUE approves the row in the same transaction. The
#'   endpoint must have checked the Curator role.
#' @return list(status, message, entry). `entry` is the status id to use for every
#'   later save; it differs from the submitted id after a fork.
#' @export
svc_status_write <- function(method, status_data, user_id, user_role, db,
                             re_review = FALSE, re_review_entity_id = NULL,
                             direct_approval = FALSE) {
  prepared <- status_write_prepare(method, status_data, db)

  result <- db_write_transaction(db, "status_write", fn = function(txn_conn) {
    status_write_mutate(
      prepared, txn_conn,
      re_review = re_review, direct_approval = direct_approval,
      user_id = as.integer(user_id), user_role = user_role,
      re_review_entity_id = re_review_entity_id
    )
  })

  list(status = 200L, message = result$message, entry = result$status_id)
}
