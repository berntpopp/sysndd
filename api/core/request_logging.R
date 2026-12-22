# api/core/request_logging.R
#
# Request timing and access logging, attached to the root router as Plumber
# preroute/postroute hooks by bootstrap/mount_endpoints.R.
#
# Two rules hold for everything in this file:
#   - Logging must never change the outcome of a request. The postroute hook runs
#     after the handler has already written to the database, so an error raised
#     here would turn a successful write into a 500 and invite a retry.
#   - A mounted sub-router strips its mount prefix from `req$PATH_INFO` and does
#     not restore it. After routing, only the path saved by the preroute hook
#     names the real endpoint; use request_full_path() (core/middleware.R).

#' Is this a request whose access-log row would only be noise (#668)?
#'
#' @param method HTTP method.
#' @param path Full request path.
request_is_probe <- function(method, path) {
  grepl("^/(api/)?health(/|$)", path) ||
    path %in% c("/metrics", "/api/metrics") ||
    identical(method, "OPTIONS")
}

#' Preroute hook: start the timer and remember the unstripped path.
request_logging_preroute <- function(req) {
  req$.full_path <- req$PATH_INFO
  external_proxy_request_reset() # #344: zero the per-request external-time accumulator
  req$.started_at <- proc.time()[["elapsed"]]
}

#' Postroute hook: write the access-log line, the timing line, and the DB row.
#'
#' The sanitized request body goes into the DB row only. A body can hold names,
#' addresses and comments, and the container log has neither the access rules nor
#' the retention of the `logging` table.
#'
#' @param req Plumber request.
#' @param res Plumber response.
#' @param logging_temp_file Log file name stored with the DB row.
request_logging_postroute <- function(req, res, logging_temp_file) {
  tryCatch(
    .request_logging_write(req, res, logging_temp_file),
    error = function(e) {
      message(sprintf("[request-logging] entry skipped: %s", conditionMessage(e)))
    }
  )
  invisible(NULL)
}

.request_logging_write <- function(req, res, logging_temp_file) {
  duration <- if (is.null(req$.started_at)) {
    NA_real_
  } else {
    proc.time()[["elapsed"]] - req$.started_at
  }
  method <- convert_empty(req$REQUEST_METHOD)
  path <- convert_empty(request_full_path(req))
  status <- convert_empty(res$status)

  log_entry <- paste(
    convert_empty(req$REMOTE_ADDR),
    convert_empty(req$HTTP_USER_AGENT),
    convert_empty(req$HTTP_HOST),
    method,
    path,
    "[redacted]",
    "[body in log table]",
    status,
    round(duration, digits = getOption("digits", 5)),
    sep = ";",
    collapse = ""
  )

  # #344: structured, greppable per-request timing with external-time attribution
  duration_ms <- duration * 1000
  slow_threshold_ms <- suppressWarnings(as.numeric(Sys.getenv("API_SLOW_REQUEST_MS", "2000")))
  if (is.na(slow_threshold_ms) || slow_threshold_ms <= 0) slow_threshold_ms <- 2000
  structured_timing <- paste0(
    "[request-timing] ",
    "lane=", api_lane(),
    " method=", method,
    " path=", path,
    " status=", status,
    " duration_ms=", as.integer(round(duration_ms)),
    " external_ms=", as.integer(round(external_proxy_request_total_ms())),
    " slow=", tolower(as.character(isTRUE(duration_ms >= slow_threshold_ms)))
  )

  if (request_is_probe(method, path)) {
    log_debug(skip_formatter(log_entry))
    log_debug(skip_formatter(structured_timing))
    return(invisible(NULL))
  }

  log_info(skip_formatter(log_entry))
  log_info(skip_formatter(structured_timing))

  log_message_to_db(
    address         = convert_empty(req$REMOTE_ADDR),
    agent           = convert_empty(req$HTTP_USER_AGENT),
    host            = convert_empty(req$HTTP_HOST),
    request_method  = method,
    path            = path,
    query           = "[redacted]",
    post            = sanitize_post_body_for_log(req),
    status          = status,
    duration        = round(duration, digits = getOption("digits", 5)),
    file            = logging_temp_file,
    modified        = Sys.time()
  )
}
