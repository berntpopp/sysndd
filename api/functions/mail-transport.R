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
#     served in between. Nothing is written to disk or to a job payload, and the
#     response cannot reveal by its timing whether a mail was sent.
#
# Background mail is best effort: a restart loses mail that is still in flight,
# and a failure is only logged. Both public flows can be repeated by the user.

MAIL_CONNECT_TIMEOUT_SECONDS <- 5L
MAIL_TOTAL_TIMEOUT_SECONDS <- 10L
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
  suppressMessages(blastula::smtp_send(
    email,
    from = from,
    to = to,
    subject = subject,
    bcc = bcc,
    credentials = credentials,
    connecttimeout = MAIL_CONNECT_TIMEOUT_SECONDS,
    timeout = MAIL_TOTAL_TIMEOUT_SECONDS
  ))
  invisible(TRUE)
}

#' Hand one composed mail to the event loop and return at once.
#'
#' @inheritParams mail_send_blocking
#' @param on_failure Function called with a reason when delivery fails.
#' @return Invisibly TRUE; raises when the mail could not be queued.
mail_send_background <- function(email, from, to, subject, bcc, credentials,
                                 on_failure = function(reason) NULL) {
  if (.mail_background$pending >= MAIL_BACKGROUND_MAX_PENDING) {
    stop("mail queue is full", call. = FALSE)
  }

  handle <- .mail_smtp_handle(email, from, to, subject, bcc, credentials)
  finish <- function(reason = NULL) {
    .mail_background$pending <- .mail_background$pending - 1L
    if (!is.null(reason)) on_failure(reason)
  }

  if (is.null(.mail_background$pool)) {
    .mail_background$pool <- curl::new_pool(total_con = 5, host_con = 2)
  }
  curl::multi_add(
    handle,
    done = function(response) {
      finish(if (response$status_code != 250L) {
        sprintf("mail server answered %s", response$status_code)
      })
    },
    fail = function(message) finish(message),
    pool = .mail_background$pool
  )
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

# Same request as curl::send_mail(), which can only be performed synchronously.
# The message comes from blastula's own MIME writer; it is not exported, but it
# is what blastula::smtp_send() uses, and renv.lock pins the version.
.mail_smtp_handle <- function(email, from, to, subject, bcc, credentials) {
  mime <- utils::getFromNamespace("generate_rfc2822", "blastula")(
    email,
    subject = subject, from = from, to = to
  )
  body <- charToRaw(paste(mime, collapse = "\r\n"))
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
    mail_rcpt = c(to, bcc),
    use_ssl = as.integer(use_ssl),
    username = credentials$user,
    password = credentials$password,
    connecttimeout = MAIL_CONNECT_TIMEOUT_SECONDS,
    timeout = MAIL_TOTAL_TIMEOUT_SECONDS
  )
}
