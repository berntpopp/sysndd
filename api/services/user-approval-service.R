# api/services/user-approval-service.R
#
# Shared account-approval steps for the three routes that can activate a user:
# PUT /api/user/approval, POST /api/user/bulk_approve and PUT /api/user/update.
#
# The order matters and is the same everywhere:
#   1. create the credential (before the transaction when many users are locked:
#      Argon2id is slow by design),
#   2. set `approved`, the abbreviation and the password in ONE transaction,
#   3. mail the user only after the commit. Mail sent earlier could name a
#      password that a rollback then discards.
#
# Every route treats a user the same way: without a password they get a temporary
# one; a password they already have (set through the reset form while waiting, or
# from before a deactivation) stays valid and the mail only says they can sign in.

#' Is an optional `user` column (password, abbreviation) filled in?
#'
#' A new signup has SQL NULL here, which arrives as NA, not as NULL or "".
svc_user_has_value <- function(password) {
  length(password) == 1L && !is.na(password) && nzchar(password)
}

#' A fresh temporary password with its hash.
svc_user_new_credential <- function() {
  temp_password <- random_password()
  list(temp_password = temp_password, hash = hash_password(temp_password))
}

#' Read and lock the rows about to be approved.
#'
#' @param user_ids Integer vector of target user ids.
#' @param conn Connection that owns the open transaction.
#' @return Tibble with the approval-relevant columns.
svc_user_lock_for_approval <- function(user_ids, conn) {
  db_execute_query(
    sprintf(
      paste(
        "SELECT user_id, user_name, email, first_name, family_name,",
        "abbreviation, approved, password",
        "FROM user WHERE user_id IN (%s) ORDER BY user_id FOR UPDATE"
      ),
      paste(rep("?", length(user_ids)), collapse = ", ")
    ),
    as.list(user_ids),
    conn = conn
  )
}

#' Activate one locked account inside the caller's transaction.
#'
#' @param user One-row tibble from `svc_user_lock_for_approval()`.
#' @param credential List from `svc_user_new_credential()`.
#' @param conn Connection that owns the open transaction.
#' @return List describing the mail to send after the commit. It carries
#'   `temp_password` only when the user had no password.
svc_user_grant_access <- function(user, credential, conn) {
  updates <- list(approved = 1)
  if (!svc_user_has_value(user$abbreviation)) {
    updates$abbreviation <- generate_initials(user$first_name, user$family_name)
  }
  # user_update() bumps session_epoch with `approved` in the same statement.
  user_update(user$user_id, updates, conn = conn)

  approval <- list(user_id = user$user_id, user_name = user$user_name, email = user$email)
  if (!svc_user_has_value(user$password)) {
    user_update_password(user$user_id, credential$hash, conn = conn)
    approval$temp_password <- credential$temp_password
  }
  approval
}

#' Tell a newly approved user that they can sign in, and with which password.
#'
#' Goes to the USER ONLY. A blind copy to the shared curator mailbox would let
#' any reader there sign in as the new user (#535 S8).
#'
#' @param approval List from `svc_user_grant_access()`.
#' @return `list(success = TRUE)` or `list(success = FALSE, error = <reason>)`.
svc_user_send_approval_email <- function(approval) {
  tryCatch(
    {
      send_noreply_email(
        email_body = email_account_approved(
          user_name = approval$user_name,
          temp_password = approval$temp_password,
          login_url = paste0(dw$base_url, "/Login")
        ),
        email_subject = "Welcome to SysNDD - Your Account Has Been Approved!",
        email_recipient = approval$email,
        html_content = TRUE
      )
      list(success = TRUE)
    },
    error = function(e) {
      log_error("Approval email failed for user_id={approval$user_id}: {conditionMessage(e)}")
      list(success = FALSE, error = conditionMessage(e))
    }
  )
}

#' Send several approval emails without holding the API process for long.
#'
#' One unreachable mail server would otherwise cost a full timeout per user.
#' When the time budget is used up the remaining users are reported as not
#' mailed; they can set a password through the password-reset form.
#'
#' @param approvals List of results from `svc_user_grant_access()`.
#' @param budget_seconds Total time after which no further mail is started.
#' @return Character vector of user names that got no email.
svc_user_send_approval_emails <- function(approvals, budget_seconds = 15) {
  started_at <- proc.time()[["elapsed"]]
  not_mailed <- character(0)
  for (approval in approvals) {
    sent <- proc.time()[["elapsed"]] - started_at < budget_seconds &&
      isTRUE(svc_user_send_approval_email(approval)$success)
    if (!sent) not_mailed <- c(not_mailed, approval$user_name)
  }
  not_mailed
}
