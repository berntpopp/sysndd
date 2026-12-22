# User Service Layer for SysNDD API
# Provides business logic for user management operations
#
# Functions accept pool as parameter (dependency injection)
# Handles role-based filtering, user approval workflow, and role updates

#' A non-Administrator caller may not modify a currently-Administrator target
#' (demotion shield; mirrors the user_bulk_delete admin protection). (#5)
#'
#' @param requesting_role Role of the caller.
#' @param target_current_roles Character vector of the target user(s)' CURRENT roles.
#' @return invisible(TRUE), or raises stop_for_forbidden (403). Not a 401: the
#'   frontend signs the caller out on 401.
assert_not_targeting_admin <- function(requesting_role, target_current_roles) {
  if (!identical(requesting_role, "Administrator") &&
        any(target_current_roles == "Administrator", na.rm = TRUE)) {
    stop_for_forbidden("Only an Administrator may modify Administrator accounts.")
  }
  invisible(TRUE)
}

#' Current role(s) of the given target user id(s), read via the pool.
user_current_roles <- function(user_ids, pool) {
  pool %>%
    dplyr::tbl("user") %>%
    dplyr::filter(user_id %in% !!user_ids) %>%
    dplyr::pull(user_role)
}


#' Delete one user row and what only that user could use
#'
#' The foreign key on `about_content` keeps published versions and clears their
#' author. A draft belongs to one author and would become unreachable.
#'
#' @param user_id Integer user ID
#' @param conn Connection that owns the open transaction
#' @return Integer count of deleted user rows
svc_user_delete_rows <- function(user_id, conn) {
  db_execute_statement(
    "DELETE FROM about_content WHERE user_id = ? AND status = 'draft'",
    list(user_id),
    conn = conn
  )
  db_execute_statement("DELETE FROM user WHERE user_id = ?", list(user_id), conn = conn)
}


#' Bulk approve multiple users atomically
#'
#' Approves multiple users in a single transaction: all of them or none. Users
#' without a password get a temporary one, mailed after the commit.
#'
#' @param user_ids Integer vector of user IDs to approve (at most 20)
#' @param approving_user_id Integer user ID performing the approval
#' @param pool Database connection pool
#' @return List with processed count, message, and `email_failed` (user names
#'   that were approved but could not be mailed)
#'
#' @examples
#' \dontrun{
#' result <- user_bulk_approve(c(42, 43, 44), 1, pool)
#' }
#'
#' @export
user_bulk_approve <- function(user_ids, approving_user_id, pool) {
  user_ids <- unique(user_ids)
  if (length(user_ids) == 0) {
    stop("user_ids cannot be empty")
  }
  if (anyNA(user_ids)) {
    stop("user_ids must be integers")
  }
  if (length(user_ids) > 20) {
    stop("Cannot process more than 20 users at once")
  }

  credentials <- lapply(user_ids, function(id) svc_user_new_credential())

  approvals <- db_with_transaction(function(txn_conn) {
    users <- svc_user_lock_for_approval(user_ids, txn_conn)

    missing <- setdiff(user_ids, users$user_id)
    if (length(missing) > 0) {
      stop(paste("User(s) not found:", paste(missing, collapse = ", ")))
    }

    already_active <- users$user_id[users$approved %in% 1]
    if (length(already_active) > 0) {
      stop(paste("User account(s) already active:", paste(already_active, collapse = ", ")))
    }

    lapply(seq_len(nrow(users)), function(i) {
      svc_user_grant_access(users[i, ], credentials[[i]], txn_conn)
    })
  }, pool_obj = pool)

  logger::log_info("Bulk approved users: ids={paste(user_ids, collapse = ',')}, by={approving_user_id}")

  email_failed <- svc_user_send_approval_emails(Filter(Negate(is.null), approvals))
  message <- paste(length(user_ids), "users approved successfully")
  if (length(email_failed) > 0) {
    message <- paste0(
      message, ", but no email could be sent to: ", paste(email_failed, collapse = ", "),
      ". Please contact them manually."
    )
  }

  list(processed = length(user_ids), message = message, email_failed = email_failed)
}


#' Bulk delete multiple users atomically
#'
#' Deletes multiple users in a single atomic transaction. All users
#' are deleted or none are (all-or-nothing guarantee).
#'
#' @param user_ids Integer vector of user IDs to delete
#' @param requesting_user_id Integer user ID performing the deletion
#' @param pool Database connection pool
#' @return List with processed count and message
#'
#' @details
#' - Validates array length <= 20 users
#' - Checks if ANY user has role="Administrator" and rejects entire request if so
#' - Wraps all deletions in database transaction
#' - Protection against accidental admin deletion
#'
#' @examples
#' \dontrun{
#' result <- user_bulk_delete(c(42, 43), 1, pool)
#' }
#'
#' @export
user_bulk_delete <- function(user_ids, requesting_user_id, pool) {
  # Validate array length
  if (length(user_ids) == 0) {
    stop("user_ids cannot be empty")
  }
  if (length(user_ids) > 20) {
    stop("Cannot process more than 20 users at once")
  }

  # First, query all user_ids to get their roles (outside transaction)
  users <- pool %>%
    tbl("user") %>%
    dplyr::filter(user_id %in% !!user_ids) %>%
    dplyr::select(user_id, user_role) %>%
    collect()

  # Check if ANY user has Administrator role
  admin_users <- users %>% dplyr::filter(user_role == "Administrator")
  if (nrow(admin_users) > 0) {
    admin_ids <- paste(admin_users$user_id, collapse = ", ")
    stop(paste("Cannot delete: selection contains admin users (IDs:", admin_ids, ")"))
  }

  # Execute all deletions in a transaction
  db_with_transaction(function(txn_conn) {
    processed <- 0

    for (user_id in user_ids) {
      rows_affected <- svc_user_delete_rows(user_id, txn_conn)

      if (rows_affected == 0) {
        stop(paste("User not found:", user_id))
      }

      processed <- processed + 1
    }

    logger::log_info("Bulk deleted users: ids={paste(user_ids, collapse = ',')}, by={requesting_user_id}")

    list(processed = processed, message = paste(processed, "users deleted successfully"))
  }, pool_obj = pool)
}


#' Bulk assign role to multiple users atomically
#'
#' Assigns a role to multiple users in a single atomic transaction.
#' All users are updated or none are (all-or-nothing guarantee).
#'
#' @param user_ids Integer vector of user IDs to update
#' @param new_role Character new role name
#' @param requesting_role Character role of user making the request
#' @param pool Database connection pool
#' @return List with processed count and message
#'
#' @details
#' - Validates array length <= 20 users
#' - Validates new_role is valid (Administrator, Curator, Reviewer, Viewer)
#' - Permission check: Curator cannot assign Administrator role
#' - Wraps all role updates in database transaction
#'
#' @examples
#' \dontrun{
#' result <- user_bulk_assign_role(c(42, 43), "Curator", "Administrator", pool)
#' }
#'
#' @export
user_bulk_assign_role <- function(user_ids, new_role, requesting_role, pool) {
  # Validate array length
  if (length(user_ids) == 0) {
    stop("user_ids cannot be empty")
  }
  if (length(user_ids) > 20) {
    stop("Cannot process more than 20 users at once")
  }

  # Validate new role
  allowed_roles <- c("Administrator", "Curator", "Reviewer", "Viewer")
  if (!new_role %in% allowed_roles) {
    stop("Invalid role specified")
  }

  # Check permissions
  if (requesting_role == "Curator" && new_role == "Administrator") {
    stop("Insufficient permissions to assign Administrator role")
  }

  # SECURITY (#5): a non-Administrator may not modify currently-Administrator
  # targets (demotion shield).
  if (!identical(requesting_role, "Administrator")) {
    assert_not_targeting_admin(requesting_role, user_current_roles(user_ids, pool))
  }

  # Execute all role updates in a transaction
  db_with_transaction(function(txn_conn) {
    processed <- 0

    for (user_id in user_ids) {
      # Update user role
      rows_affected <- db_execute_statement(
        "UPDATE user SET user_role = ?, session_epoch = session_epoch + 1 WHERE user_id = ?",
        list(new_role, user_id),
        conn = txn_conn
      )

      if (rows_affected == 0) {
        stop(paste("User not found:", user_id))
      }

      processed <- processed + 1
    }

    logger::log_info("Bulk assigned role",
                     count = processed,
                     new_role = new_role)

    list(processed = processed, message = paste(processed, "users assigned to", new_role, "role successfully"))
  }, pool_obj = pool)
}
