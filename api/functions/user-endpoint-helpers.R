# api/functions/user-endpoint-helpers.R

#' Shared password complexity rule for the change and reset flows
#'
#' A candidate password must be longer than 7 characters and contain at least
#' one lowercase letter, one uppercase letter, one digit, and one of the
#' permitted special characters (`!@#$%^&*`).
#'
#' @param password Candidate password string.
#' @return `TRUE` when the password satisfies every rule, otherwise `FALSE`.
#' @export
password_meets_complexity <- function(password) {
  nchar(password) > 7 &&
    grepl("[a-z]", password) &&
    grepl("[A-Z]", password) &&
    grepl("\\d", password) &&
    grepl("[!@#$%^&*]", password)
}

#' Validate a new-password pair for the change/reset flows
#'
#' Confirms the new password and its confirmation match, optionally differ from
#' the current password (password-change flow only), and satisfy the shared
#' complexity rule. The reset flow has no current password and omits `old_pass`.
#'
#' @param new_pass_1 The proposed new password.
#' @param new_pass_2 The confirmation of the new password.
#' @param old_pass Optional current password. When supplied, the new password
#'   must differ from it; the reset flow passes `NULL`.
#' @return `TRUE` when the pair is valid, otherwise `FALSE`.
#' @export
new_password_valid <- function(new_pass_1, new_pass_2, old_pass = NULL) {
  (new_pass_1 == new_pass_2) &&
    (is.null(old_pass) || new_pass_1 != old_pass) &&
    password_meets_complexity(new_pass_1)
}

#' The one answer to every well-formed password-reset request
#'
#' Identical for known and unknown addresses and for delivered and failed mail,
#' so the endpoint cannot be used to find out who has an account.
#'
#' @return `list(status = <int>, body = <list>)`.
password_reset_generic_response <- function() {
  list(
    status = 200L,
    body = list(
      message = paste0(
        "If an account exists for that email address, ",
        "a password reset link has been sent."
      )
    )
  )
}

#' Fingerprint of the stored password, carried by a reset token
#'
#' Ties the token to the password it was issued for: once the password changes,
#' the fingerprint no longer matches and the link is spent. HMAC-SHA256 with the
#' server's salt as key, because a token is readable by whoever holds it and must
#' not help to guess the stored value.
#'
#' @param password Stored `user.password` value; NA for an account without one.
#' @param dw Config object (`salt`).
#' @return Hex string.
password_reset_fingerprint <- function(password, dw) {
  as.character(openssl::sha256(
    paste0("password-reset:", if (is.na(password)) "" else password),
    key = as.character(dw$salt[[1]])
  ))
}

#' Email a one-time password-reset link, best-effort
#'
#' Side-effect-injectable core of `POST /api/user/password/reset/request`, so the
#' flow can be unit-tested without a live SMTP relay or database. The endpoint
#' runs it after the response has been sent (see
#' `svc_user_password_reset_request()`).
#'
#' Behaviour (see `test-unit-password-reset-request.R`):
#' - Syntactically invalid email -> `400` (a client input error, not enumeration).
#' - Any other outcome -> `password_reset_generic_response()`.
#' - An address without an account goes through the same steps for a placeholder
#'   account that no row matches, and its mail is composed but not sent. The API
#'   is one process, so work that is only done for real accounts would show in
#'   the waiting time of the next request.
#' - Email delivery is BEST-EFFORT: a send failure (most commonly an SMTP
#'   outage) is logged loudly and swallowed, mirroring signup (#470).
#'
#' @param email_request Raw email string from the request body.
#' @param user_table `user` rows that may match (needs `user_id`, `user_name`,
#'   `email`, `password`).
#' @param dw Config object (`secret`, `salt`, `refresh`, `base_url`).
#' @param send_email Mailer, injectable for tests. Defaults to
#'   `send_noreply_email`.
#' @param update_reset_date Reset-date writer, injectable for tests. Defaults to
#'   stamping `password_reset_date` via `user_update`.
#' @return `list(status = <int>, body = <list>)` for the handler to emit.
#' @export
process_password_reset_request <- function(
  email_request,
  user_table,
  dw,
  send_email = send_noreply_email,
  update_reset_date = function(user_id, ts) {
    # UTC, because that is how the column is read back and compared with `iat`.
    user_update(user_id, list(
      password_reset_date = format(ts, "%Y-%m-%d %H:%M:%S", tz = "UTC")
    ))
  }
) {
  generic_ok <- password_reset_generic_response()

  if (!is_valid_email(email_request)) {
    return(list(status = 400L, body = list(error = "Invalid Parameter Value Error.")))
  }

  # Case-insensitive lookup, first match only. Emails are unique in practice,
  # but a case-only collision must not produce a vector-valued JWT claim.
  matched <- user_table %>%
    dplyr::mutate(email_lower = stringr::str_to_lower(.data$email)) %>%
    dplyr::filter(.data$email_lower == stringr::str_to_lower(email_request)) %>%
    dplyr::slice(1L)

  known <- nrow(matched) > 0L
  account <- if (known) {
    matched
  } else {
    list(user_id = 0L, user_name = "placeholder", email = email_request, password = NA_character_)
  }

  log_failure <- function(reason) {
    msg <- sprintf(
      "[password-reset] token processed but delivery FAILED for user_id=%s: %s",
      account$user_id, reason
    )
    if (requireNamespace("logger", quietly = TRUE)) {
      logger::log_error(logger::skip_formatter(msg))
    } else {
      message(msg)
    }
  }

  # Mint the reset token, stamp the reset date, and email the link. The whole
  # block is best-effort: any failure (SMTP outage, transient DB error) is logged
  # and swallowed.
  tryCatch(
    {
      ts <- Sys.time()
      key <- charToRaw(
        if (is.list(dw$secret)) as.character(dw$secret[[1]]) else as.character(dw$secret)
      )

      update_reset_date(account$user_id, ts)

      claim <- jose::jwt_claim(
        user_id = account$user_id,
        user_name = account$user_name,
        email = account$email,
        hash = password_reset_fingerprint(account$password, dw),
        # Not a session: require_auth() refuses any token with a purpose.
        purpose = JWT_PURPOSE_PASSWORD_RESET,
        iat = as.integer(ts),
        exp = as.integer(ts) + dw$refresh
      )
      jwt <- jose::jwt_encode_hmac(claim, secret = key)
      reset_url <- paste0(dw$base_url, "/PasswordReset/", jwt)

      email_html <- email_password_reset(
        reset_url = reset_url,
        user_name = account$user_name,
        expiry_minutes = round(dw$refresh / 60)
      )

      send_email(
        email_body = email_html,
        email_subject = "Reset Your SysNDD Password",
        email_recipient = account$email,
        html_content = TRUE,
        background = TRUE,
        on_failure = log_failure,
        dry_run = !known
      )
    },
    error = function(e) log_failure(conditionMessage(e))
  )

  generic_ok
}
