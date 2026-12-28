# functions/mail-transport.R
#
# How account mail leaves the API process. The API is one single-threaded
# process per container, so while it waits for a mail server it answers nobody.
#
# Two paths:
#   - mail_send_blocking(): waits for the result, for authenticated admin routes
#     that report "email sent / not sent". The wait is bounded.
#   - mail_send_background(): for the public signup and password-reset routes.
#     The SMTP conversation runs on libcurl's non-blocking interface, driven by
#     the same `later` event loop that serves requests, so other requests are
#     served in between. Nothing is written to disk or to a job payload.
#
# Both keep their connections apart from the API's web requests. Never call
# blastula::smtp_send() or curl::send_mail(): they use curl's shared connection
# store, and libcurl 8.5 (Ubuntu 24.04) reads invalid memory when a mail starts
# while that store holds an idle HTTP/2 connection. That ends the R process.
#
# Only the conversation runs in between requests. Composing the message takes
# around 100 ms of R time, which the next request waits for. A caller that must
# not show whether it sends (password reset) therefore composes in either case
# and passes `dry_run = TRUE` when nobody is to get the mail.
#
# Background mail is best effort: a restart loses mail that is still in flight,
# and a failure is only logged. Both public flows can be repeated by the user.

MAIL_CONNECT_TIMEOUT_SECONDS <- 5L
MAIL_TOTAL_TIMEOUT_SECONDS <- 10L
# libcurl's clock also runs while a long request keeps the process busy, and
# nobody waits for these mails, so they get more time.
MAIL_BACKGROUND_CONNECT_TIMEOUT_SECONDS <- 20L
MAIL_BACKGROUND_TOTAL_TIMEOUT_SECONDS <- 30L
MAIL_BACKGROUND_POLL_SECONDS <- 0.05
# Upper bound for queued background mail, so a dead mail server cannot make the
# queue grow without limit.
MAIL_BACKGROUND_MAX_PENDING <- 50L

.mail_background <- new.env(parent = emptyenv())
.mail_background$pool <- NULL
.mail_background$pending <- 0L
.mail_background$scheduled <- FALSE

#' Send one composed mail and wait for the server's answer.
#'
#' @param email A blastula email object.
#' @param from,to,subject,bcc,credentials As in `blastula::smtp_send()`.
#' @return Invisibly TRUE; raises when the mail was not accepted.
mail_send_blocking <- function(email, from, to, subject, bcc, credentials) {
  handle <- .mail_smtp_handle(
    .mail_body(email, from, to, subject), from, c(to, bcc), credentials,
    connecttimeout = MAIL_CONNECT_TIMEOUT_SECONDS,
    timeout = MAIL_TOTAL_TIMEOUT_SECONDS
  )
  problem <- "the mail server gave no answer"
  pool <- curl::new_pool()
  curl::multi_add(
    handle,
    done = function(response) problem <<- .mail_problem(response),
    fail = function(message) problem <<- message,
    pool = pool
  )
  curl::multi_run(pool = pool)
  if (!is.null(problem)) {
    stop("mail was not sent: ", problem, call. = FALSE)
  }
  invisible(TRUE)
}

#' Hand one composed mail to the event loop and return at once.
#'
#' A mail that timed out is tried once more: the usual reason is a request that
#' blocked the process, not the mail server. In the worst case the server had
#' already taken the first copy and the user gets the mail twice.
#'
#' @inheritParams mail_send_blocking
#' @param on_failure Function called with a reason when delivery fails.
#' @param dry_run Logical; do all the work except sending.
#' @return Invisibly TRUE; raises when the mail could not be queued.
mail_send_background <- function(email, from, to, subject, bcc, credentials,
                                 on_failure = function(reason) NULL, dry_run = FALSE) {
  if (.mail_background$pending >= MAIL_BACKGROUND_MAX_PENDING) {
    stop("mail queue is full", call. = FALSE)
  }

  body <- .mail_body(email, from, to, subject)
  new_handle <- function() {
    .mail_smtp_handle(
      body, from, c(to, bcc), credentials,
      connecttimeout = MAIL_BACKGROUND_CONNECT_TIMEOUT_SECONDS,
      timeout = MAIL_BACKGROUND_TOTAL_TIMEOUT_SECONDS
    )
  }
  handle <- new_handle()
  if (isTRUE(dry_run)) {
    return(invisible(TRUE))
  }

  if (is.null(.mail_background$pool)) {
    .mail_background$pool <- curl::new_pool(total_con = 5, host_con = 2)
  }
  finish <- function(reason = NULL) {
    .mail_background$pending <- .mail_background$pending - 1L
    if (!is.null(reason)) on_failure(reason)
  }
  start <- function(handle, may_retry) {
    curl::multi_add(
      handle,
      done = function(response) finish(.mail_problem(response)),
      fail = function(message) {
        if (may_retry && grepl("time[d]?[ -]?out", message, ignore.case = TRUE)) {
          logger::log_warn("[mail] background send timed out, trying once more")
          return(start(new_handle(), may_retry = FALSE))
        }
        finish(message)
      },
      pool = .mail_background$pool
    )
  }
  start(handle, may_retry = TRUE)
  .mail_background$pending <- .mail_background$pending + 1L
  .mail_background_schedule()
  invisible(TRUE)
}

#' Run work after the current response has been handed to the web server.
#'
#' An error that escapes a `later` callback ends `pr_run()` and with it the API,
#' so everything is caught here.
#'
#' @param work Function without arguments.
#' @param label Short name for the log line.
run_after_response <- function(work, label) {
  later::later(function() {
    tryCatch(
      work(),
      error = function(e) {
        logger::log_error("[{label}] background work failed: {conditionMessage(e)}")
      }
    )
  })
  invisible(NULL)
}

.mail_background_schedule <- function() {
  if (.mail_background$scheduled) {
    return(invisible(NULL))
  }
  .mail_background$scheduled <- TRUE
  later::later(.mail_background_step, delay = MAIL_BACKGROUND_POLL_SECONDS)
  invisible(NULL)
}

.mail_background_step <- function() {
  .mail_background$scheduled <- FALSE
  tryCatch(
    curl::multi_run(timeout = 0, pool = .mail_background$pool),
    error = function(e) {
      logger::log_error("[mail] background step failed: {conditionMessage(e)}")
    }
  )
  if (.mail_background$pending > 0L) {
    .mail_background_schedule()
  }
}

# NULL when the mail server took the message, otherwise the reason.
.mail_problem <- function(response) {
  if (response$status_code != 250L) sprintf("mail server answered %s", response$status_code)
}

# The message comes from blastula's own MIME writer; it is not exported, but it
# is what blastula::smtp_send() uses, and renv.lock pins the version.
.mail_body <- function(email, from, to, subject) {
  mime <- utils::getFromNamespace("generate_rfc2822", "blastula")(
    email,
    subject = subject, from = from, to = to
  )
  charToRaw(paste(mime, collapse = "\r\n"))
}

# Same request as curl::send_mail(), but the caller chooses the connection pool.
# A handle can be used for one attempt only: it remembers how much was read.
.mail_smtp_handle <- function(body, from, recipients, credentials, connecttimeout, timeout) {
  offset <- 0L
  read_body <- function(nbytes, ...) {
    end <- min(offset + nbytes, length(body))
    chunk <- if (end > offset) body[(offset + 1L):end] else raw(0)
    offset <<- end
    chunk
  }

  scheme <- if (identical(as.integer(credentials$port), 465L)) "smtps" else "smtp"
  use_ssl <- credentials$use_ssl %||% "try"
  if (is.character(use_ssl)) {
    use_ssl <- switch(use_ssl, no = 0L, try = 1L, force = 2L, 1L)
  }
  curl::new_handle(
    url = sprintf("%s://%s:%s", scheme, credentials$host, credentials$port),
    upload = TRUE,
    readfunction = read_body,
    mail_from = from,
    mail_rcpt = recipients,
    use_ssl = as.integer(use_ssl),
    username = credentials$user,
    connecttimeout = connecttimeout,
    timeout = timeout,
    .list = credentials["password"]
  )
}
