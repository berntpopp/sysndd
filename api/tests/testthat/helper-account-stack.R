# tests/testthat/helper-account-stack.R
#
# The real account code (db-helpers, core, repositories, services) on a real
# pool to the test database, for integration tests of user, auth, log and About
# routes. Only outgoing mail is replaced, by a recorder.
#
# db_with_transaction() commits on its own pooled connection, so these tests
# cannot run inside with_test_db_transaction(). Rows carry the prefix below and
# are deleted instead.

ACCOUNT_TEST_PREFIX <- "zz_acct_"

local_account_stack <- function(frame = parent.frame()) {
  skip_if_no_test_db()
  config <- get_test_config()
  test_pool <- pool::dbPool(
    RMariaDB::MariaDB(),
    dbname = config$dbname, host = config$host, user = config$user,
    password = config$password, port = as.integer(config$port)
  )
  withr::defer(pool::poolClose(test_pool), envir = frame)

  had_pool <- exists("pool", envir = .GlobalEnv, inherits = FALSE)
  old_pool <- if (had_pool) base::get("pool", envir = .GlobalEnv)
  assign("pool", test_pool, envir = .GlobalEnv)
  withr::defer(
    if (had_pool) assign("pool", old_pool, envir = .GlobalEnv) else rm("pool", envir = .GlobalEnv),
    envir = frame
  )

  suppressPackageStartupMessages({
    library(dplyr)
    library(stringr)
    library(logger)
    library(jose)
  })

  env <- new.env(parent = globalenv())
  env$`%||%` <- rlang::`%||%`
  env$pool <- test_pool
  env$dw <- list(
    secret = "integration-test-secret", salt = "integration-salt", refresh = 3600,
    token_expiry = 3600, base_url = "https://sysndd.example"
  )
  for (file in c(
    "functions/db-helpers.R", "functions/response-helpers.R", "core/errors.R",
    "core/responses.R", "core/security.R",
    "core/logging_sanitizer.R", "functions/per-caller-throttle.R",
    "functions/auth-endpoint-throttle.R", "core/middleware.R", "core/filters.R",
    "functions/mail-transport.R", "functions/account-helpers.R",
    "functions/email-templates.R", "functions/data-helpers.R",
    "functions/user-repository.R", "functions/user-endpoint-helpers.R",
    "services/auth-service.R", "services/about-endpoint-service.R",
    "services/user-approval-service.R", "services/user-service.R",
    "services/user-account-endpoint-service.R", "services/user-bulk-endpoint-service.R",
    "services/user-password-profile-endpoint-service.R"
  )) {
    source_api_file(file, local = FALSE, envir = env)
  }

  env$sent <- list()
  env$mail_error <- NULL
  # What a second connection saw at the moment of sending, i.e. committed state.
  env$approved_when_sent <- integer(0)
  env$send_noreply_email <- function(email_body, email_subject, email_recipient, ..., dry_run = FALSE) {
    if (isTRUE(dry_run)) return("Request mail send!")
    committed <- DBI::dbGetQuery(
      test_pool, "SELECT approved FROM user WHERE email = ?",
      params = list(email_recipient)
    )
    env$approved_when_sent <- c(env$approved_when_sent, committed$approved)
    env$sent[[length(env$sent) + 1L]] <- list(
      to = email_recipient, subject = email_subject, body = email_body, args = list(...)
    )
    if (!is.null(env$mail_error)) stop(env$mail_error)
    "Request mail send!"
  }

  issue_password <- env$random_password
  env$issued_passwords <- character(0)
  env$random_password <- function() {
    password <- issue_password()
    env$issued_passwords <- c(env$issued_passwords, password)
    password
  }

  clean <- function() {
    DBI::dbExecute(test_pool, sprintf(
      "DELETE FROM about_content WHERE user_id IN (SELECT user_id FROM user WHERE user_name LIKE '%s%%')",
      ACCOUNT_TEST_PREFIX
    ))
    DBI::dbExecute(
      test_pool, sprintf("DELETE FROM user WHERE user_name LIKE '%s%%'", ACCOUNT_TEST_PREFIX)
    )
  }
  clean()
  withr::defer(clean(), envir = frame, priority = "first")
  env
}

# Insert a user and return the id. `password = NA` is what a signup leaves.
account_stack_user <- function(env, name, ..., approved = 0L, password = NA_character_,
                               role = "Viewer") {
  values <- utils::modifyList(
    list(
      user_name = paste0(ACCOUNT_TEST_PREFIX, name),
      email = paste0(name, "@acct.example"),
      first_name = "Ada", family_name = "Lovelace",
      user_role = role, approved = approved, password = password
    ),
    list(...)
  )
  DBI::dbExecute(
    env$pool,
    sprintf(
      "INSERT INTO user (%s) VALUES (%s)",
      paste(names(values), collapse = ", "), paste(rep("?", length(values)), collapse = ", ")
    ),
    params = unname(values)
  )
  DBI::dbGetQuery(
    env$pool, "SELECT user_id FROM user WHERE user_name = ?", params = list(values$user_name)
  )$user_id[1]
}

account_stack_row <- function(env, user_id) {
  DBI::dbGetQuery(env$pool, "SELECT * FROM user WHERE user_id = ?", params = list(user_id))
}
