# api/services/user-account-endpoint-service.R
#
# Endpoint service for the account-mutation routes in
# endpoints/user_endpoints.R: approval, role change, delete, and the
# Administrator bulk-field update. `require_role()` gates and the
# admin-target shield (`assert_not_targeting_admin()`, #5) stay in the
# endpoint shells; these `svc_` functions hold the request-processing logic
# behind them.

#' Fetch the approval-relevant columns for a single target user.
#'
#' Used by the `PUT /api/user/approval` shell before the existence check and
#' admin-target shield.
#'
#' @param user_id_approval Integer target user id.
#' @return Zero- or one-row tibble.
svc_user_fetch_for_approval <- function(user_id_approval) {
  pool %>%
    tbl("user") %>%
    dplyr::select(user_id, user_name, approved, first_name, family_name, email, user_role) %>%
    dplyr::filter(user_id == user_id_approval) %>%
    collect()
}

#' Approve or reject a pending user application.
#'
#' Behind `PUT /api/user/approval`, called after the shell has already
#' fetched `user_table` (existence-checked) and cleared the admin-target
#' shield.
#'
#' @param req Plumber request (needs `req$user_id` for the audit log line).
#' @param res Plumber response (mutated on already-active/email-failure paths).
#' @param user_table Single-row tibble for the target user.
#' @param user_id_approval Integer target user id.
#' @param status_approval Logical: `TRUE` approves, `FALSE` rejects.
#' @return List response body.
svc_user_approval_apply <- function(req, res, user_table, user_id_approval, status_approval) {
  already_active <- function() {
    res$status <- 409
    list(error = "User account already active.")
  }

  if (user_table$approved[1] %in% 1) {
    return(already_active())
  }

  # Handle rejection (simpler path first)
  if (!isTRUE(status_approval)) {
    # `approved = 0` is also what a deactivated account looks like, so the rule of
    # the delete routes applies here too, whoever asks.
    if ("Administrator" %in% user_table$user_role) {
      res$status <- 403
      return(list(error = "Cannot delete an Administrator account. Change the role first."))
    }
    # The account may have been approved or promoted since the caller looked it
    # up, so both conditions are repeated in the statement that deletes it.
    deleted <- db_execute_statement(
      paste(
        "DELETE FROM user WHERE user_id = ? AND COALESCE(approved, 0) <> 1",
        "AND COALESCE(user_role, '') <> 'Administrator'"
      ),
      list(user_id_approval)
    )
    if (deleted == 0) {
      return(already_active())
    }
    log_info("User rejected and deleted: user_id={user_id_approval}, by={req$user_id}")
    return(list(message = "User application rejected.", user_id = user_id_approval))
  }

  # Handle approval
  credential <- svc_user_new_credential()
  approval <- db_with_transaction(function(txn_conn) {
    user <- svc_user_lock_for_approval(user_id_approval, txn_conn)
    if (nrow(user) == 0 || user$approved[1] %in% 1) {
      return(NULL)
    }
    svc_user_grant_access(user, credential, txn_conn)
  }, pool_obj = pool)

  if (is.null(approval)) {
    return(already_active())
  }

  # Sanitize the stored user_name before logging: a legacy row predating the
  # signup control-char guard could otherwise forge log lines (#535 S8).
  log_info(
    "User approved",
    user_id = user_id_approval, user_name = sanitize_log_value(user_table$user_name), by = req$user_id
  )

  email_result <- svc_user_send_approval_email(approval)

  # Return response with email status
  if (email_result$success) {
    return(list(
      message = "User approved successfully.",
      user_id = user_id_approval,
      user_name = user_table$user_name,
      email_sent = TRUE
    ))
  } else {
    # User is approved but email failed - alert curator
    res$status <- 200
    return(list(
      message = "User approved but email delivery failed. Please contact user manually.",
      user_id = user_id_approval,
      user_name = user_table$user_name,
      email = user_table$email,
      email_sent = FALSE,
      email_error = email_result$error
    ))
  }
}

#' Apply a role assignment once permission tiering has been decided.
#'
#' Behind `PUT /api/user/change_role`, called after the shell's admin-target
#' shield check.
#'
#' @param req Plumber request (needs `req$user_role`).
#' @param res Plumber response (mutated on the 403 path).
#' @param user_id_role Integer target user id.
#' @param role_assigned Character role to assign.
#' @return List response body, or nothing (Plumber default) on success.
svc_user_change_role <- function(req, res, user_id_role, role_assigned) {
  if (req$user_role == "Administrator") {
    # Admin can assign any role
    user_update(user_id_role, list(user_role = role_assigned))
  } else if (role_assigned %in% c("Curator", "Reviewer", "Viewer")) {
    # Curator can assign non-Administrator roles
    user_update(user_id_role, list(user_role = role_assigned))
  } else {
    res$status <- 403
    return(list(error = "Insufficient rights. Curators cannot assign Administrator role."))
  }
}

#' Delete a user account by id.
#'
#' Behind `DELETE /api/user/delete` (Administrator-only). Like bulk delete, it
#' refuses Administrator targets, so an admin cannot remove another admin or
#' themselves by accident; change the role first. Published About page versions
#' stay (the foreign key clears their author); the user's own draft goes.
#'
#' @param req Plumber request (needs `req$user_id` for the audit log line).
#' @param res Plumber response (mutated on every non-200 path).
#' @param user_id Target user id (character/integer, as received from Plumber).
#' @return List response body.
svc_user_delete <- function(req, res, user_id) {
  user_id <- suppressWarnings(as.integer(user_id))

  if (length(user_id) != 1L || is.na(user_id) || user_id <= 0) {
    res$status <- 400
    return(list(error = "Invalid user_id provided."))
  }

  target <- db_execute_query(
    "SELECT user_role FROM user WHERE user_id = ?",
    list(user_id)
  )

  if (nrow(target) == 0) {
    res$status <- 404
    return(list(error = "User not found."))
  }

  if ("Administrator" %in% target$user_role) {
    res$status <- 403
    return(list(error = "Cannot delete an Administrator account. Change the role first."))
  }

  deleted <- tryCatch(
    db_with_transaction(function(txn_conn) {
      svc_user_delete_rows(user_id, txn_conn)
    }, pool_obj = pool),
    error = function(e) {
      log_error("User delete failed for user_id={user_id}: {conditionMessage(e)}")
      NULL
    }
  )

  if (is.null(deleted)) {
    res$status <- 500
    return(list(error = "Failed to delete user."))
  }

  log_info("User deleted: user_id={user_id}, by={req$user_id}")
  list(message = "User successfully deleted.")
}

#' Update arbitrary user detail fields, including the approval side effects.
#'
#' Behind `PUT /api/user/update` (Administrator-only).
#'
#' @param req Plumber request (needs `req$argsBody$user_details`).
#' @param res Plumber response (mutated on every validation/error path).
#' @return List response body, or `res` on the two `jsonlite`-serialized
#'   validation-error paths (matching the pre-extraction handler).
svc_user_update_details <- function(req, res) {
  user_details <- req$argsBody$user_details

  if (is.null(user_details$user_id)) {
    res$status <- 400
    res$body <- jsonlite::toJSON(auto_unbox = TRUE, list(
      status = 400,
      message = "The user_id field is required."
    ))
    return(res)
  }

  if (!is.null(user_details$approved)) {
    approved <- user_details$approved
    if (approved %in% c(TRUE, "TRUE", "1", 1)) {
      user_details$approved <- 1
    } else if (approved %in% c(FALSE, "FALSE", "0", 0)) {
      user_details$approved <- 0
    } else {
      res$status <- 400
      res$body <- jsonlite::toJSON(auto_unbox = TRUE, list(
        status = 400,
        message = "Invalid value for approved field."
      ))
      return(res)
    }

    if (user_details$approved == 1) {
      if (is.null(user_details$abbreviation) || user_details$abbreviation == "") {
        res$status <- 400
        res$body <- jsonlite::toJSON(auto_unbox = TRUE, list(
          status = 400,
          message = "Abbreviation must be set for approval."
        ))
        return(res)
      }
    }
  }

  # Build updates list for user_update
  updates <- user_details[!names(user_details) %in% c("user_id", "password", "user_password_hash")]
  # Checked here as well, because the transaction would turn the 400 into a 500.
  assert_user_update_fields(updates)
  approving <- identical(updates$approved, 1)

  # Field changes, approval and temporary password belong together: committing
  # `approved` first would leave an active account without a password whenever a
  # later step fails.
  approval <- NULL
  failure <- tryCatch(
    {
      approval <- db_with_transaction(function(txn_conn) {
        before <- if (approving) svc_user_lock_for_approval(user_details$user_id, txn_conn)
        user_update(user_details$user_id, updates, conn = txn_conn)
        # The edit form sends `approved` with every change, so an account that is
        # already in use must not be welcomed again.
        in_use <- approving && any(before$approved %in% 1 & svc_user_has_value(before$password))
        if (!approving || nrow(before) == 0 || in_use) {
          return(NULL)
        }
        # Read again: the name or address may just have been corrected.
        user <- svc_user_lock_for_approval(user_details$user_id, txn_conn)
        svc_user_grant_access(user, svc_user_new_credential(), txn_conn)
      }, pool_obj = pool)
      NULL
    },
    error = conditionMessage
  )

  if (!is.null(failure)) {
    conflict <- user_duplicate_message(failure)
    if (!is.null(conflict)) {
      res$status <- 400
      return(list(error = conflict))
    }
    res$status <- 500
    return(list(error = paste("Failed to update user details:", failure)))
  }

  if (is.null(approval)) {
    return(list(message = "User details updated successfully."))
  }

  email_result <- svc_user_send_approval_email(approval)
  if (email_result$success) {
    return(list(message = "User details updated successfully.", email_sent = TRUE))
  }
  list(
    message = paste(
      "User details updated and account approved, but the user could not be",
      "notified by email. Please contact the user manually."
    ),
    email_sent = FALSE,
    email_error = email_result$error
  )
}
