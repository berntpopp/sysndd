# tests/testthat/helper-mailpit.R
# Mailpit API helpers for email integration tests
#
# These functions provide access to the Mailpit test email server.
# Uses httr2 for HTTP requests to Mailpit REST API.

#' Base URL of the Mailpit HTTP API
mailpit_base_url <- function() {
  Sys.getenv("MAILPIT_URL", "http://localhost:8025")
}


#' Check if Mailpit is available
#'
#' Attempts to connect to Mailpit API and returns TRUE/FALSE.
#' Used internally by skip_if_no_mailpit().
#'
#' @param mailpit_url Base URL for Mailpit (default: `MAILPIT_URL` or http://localhost:8025)
#' @return Logical indicating if Mailpit is available
mailpit_available <- function(mailpit_url = mailpit_base_url()) {
  tryCatch({
    resp <- httr2::request(paste0(mailpit_url, "/api/v1/messages")) |>
      httr2::req_timeout(2) |>
      httr2::req_perform()
    httr2::resp_status(resp) == 200
  }, error = function(e) FALSE)
}


#' Skip test if Mailpit not available
#'
#' Call at the start of integration tests that require Mailpit.
#' Provides informative skip message.
#'
#' @examples
#' test_that("email sends correctly", {
#'   skip_if_no_mailpit()
#'   # ... test code ...
#' })
skip_if_no_mailpit <- function() {
  if (!mailpit_available()) {
    skip_or_fail_without_service(
      "Mailpit not available (start with: docker compose -f docker-compose.dev.yml up -d mailpit)"
    )
  }
}


#' Get all messages from Mailpit
#'
#' Returns the message list from Mailpit inbox.
#'
#' @param mailpit_url Base URL for Mailpit
#' @return List with messages array and total count
mailpit_get_messages <- function(mailpit_url = mailpit_base_url()) {
  resp <- httr2::request(paste0(mailpit_url, "/api/v1/messages")) |>
    httr2::req_perform()
  httr2::resp_body_json(resp)
}


#' Search messages in Mailpit
#'
#' Searches Mailpit inbox using query string.
#'
#' @param query Search query (email address, subject text, etc.)
#' @param mailpit_url Base URL for Mailpit
#' @return List with matching messages
mailpit_search <- function(query, mailpit_url = mailpit_base_url()) {
  resp <- httr2::request(paste0(mailpit_url, "/api/v1/search")) |>
    httr2::req_url_query(query = query) |>
    httr2::req_perform()
  httr2::resp_body_json(resp)
}


#' Delete all messages in Mailpit
#'
#' Clears Mailpit inbox. Call before tests for isolation.
#'
#' @param mailpit_url Base URL for Mailpit
#' @return Invisible TRUE on success
mailpit_delete_all <- function(mailpit_url = mailpit_base_url()) {
  httr2::request(paste0(mailpit_url, "/api/v1/messages")) |>
    httr2::req_method("DELETE") |>
    httr2::req_perform()
  invisible(TRUE)
}


#' Get message count in Mailpit
#'
#' Returns total number of messages in inbox.
#'
#' @param mailpit_url Base URL for Mailpit
#' @return Integer message count
mailpit_message_count <- function(mailpit_url = mailpit_base_url()) {
  messages <- mailpit_get_messages(mailpit_url)
  messages$total %||% 0
}


#' Wait for message to appear in Mailpit
#'
#' Polls Mailpit until a message matching the query appears or timeout.
#' Useful when email sending is asynchronous.
#'
#' Delegates to `wait_for()` from `helper-wait.R` so that the poll cadence
#' is uniform across the test suite and timeouts produce diagnostic errors
#' (attempt count, last observed value) rather than a bare "Timeout" string.
#'
#' @param query Search query (typically recipient email)
#' @param timeout_seconds Maximum time to wait (default: 10)
#' @param mailpit_url Base URL for Mailpit
#' @param interval Poll interval in seconds (default: 0.1)
#' @return First matching message, or error on timeout
mailpit_wait_for_message <- function(
    query,
    timeout_seconds = 10,
    mailpit_url = mailpit_base_url(),
    interval = 0.1) {
  wait_for(
    condition = function() {
      result <- mailpit_search(query, mailpit_url)
      if (!is.null(result$total) && result$total > 0) {
        return(result$messages[[1]])
      }
      NULL
    },
    timeout = timeout_seconds,
    label = paste0("mailpit message matching '", query, "' at ", mailpit_url),
    interval = interval
  )
}


#' Get full message by ID
#'
#' Retrieves complete message content including body.
#'
#' @param message_id Mailpit message ID
#' @param mailpit_url Base URL for Mailpit
#' @return Full message object with Text and HTML body
mailpit_get_message <- function(message_id, mailpit_url = mailpit_base_url()) {
  resp <- httr2::request(paste0(mailpit_url, "/api/v1/message/", message_id)) |>
    httr2::req_perform()
  httr2::resp_body_json(resp)
}


#' Extract token from email body
#'
#' Extracts a JWT token from the email body using regex pattern matching.
#' Used for password reset flow where token is embedded in URL.
#'
#' @param message_id Mailpit message ID (from mailpit_wait_for_message)
#' @param pattern Regex pattern to extract token (default: /PasswordReset/ URLs)
#' @param mailpit_url Base URL for Mailpit
#' @return Extracted token string, or error if not found
extract_token_from_email <- function(
    message_id,
    pattern = "/PasswordReset/([A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+)",
    mailpit_url = mailpit_base_url()) {

  # Fetch full message content
  full_message <- mailpit_get_message(message_id, mailpit_url)

  # Get text body (prefer plain text over HTML per CONTEXT.md)
  email_body <- full_message$Text
  if (is.null(email_body) || email_body == "") {
    email_body <- full_message$HTML
  }

  if (is.null(email_body) || email_body == "") {
    stop("Email body is empty - cannot extract token")
  }

  # Extract token using regex
  match <- regmatches(email_body, regexpr(pattern, email_body, perl = TRUE))

  if (length(match) == 0 || match == "") {
    stop(paste("Could not extract token from email body with pattern:", pattern))
  }

  # Extract just the token part (the captured group)
  token <- sub(".*/PasswordReset/", "", match)

  # Validate token format - JWT has 3 parts separated by dots
  if (!grepl("^[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+\\.[A-Za-z0-9_-]+$", token)) {
    stop(paste("Extracted token does not appear to be valid JWT format:", token))
  }

  token
}
