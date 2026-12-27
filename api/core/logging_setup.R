# api/core/logging_setup.R
#
# How `logger` renders and stores messages in the API and the durable worker.
#
# Call sites pass details in two ways: log_info("user {id} saved") and
# log_info("User saved", user_id = id). logger's default formatter only knows the
# first form and drops named values the message does not mention, so
# "Insufficient privileges" lines said neither who nor where.

.LOG_FIELD_MAX_CHARS <- 500L
.LOG_SENSITIVE_FIELD <- "pass|secret|token|authorization|api_?key|jwt|credential"

#' logger formatter: glue message plus `| name=value` for the remaining fields
#'
#' - Only a message written as a literal in the source is a template. A message
#'   assembled at run time can contain request data, and glue would run any
#'   `{code}` in it.
#' - Values that belong to a sensitive name are redacted.
#' - Line breaks are flattened, so one message cannot imitate several.
#' - A message that cannot be formatted is logged as written; logging never fails
#'   the request.
#'
#' Arguments follow logger's formatter contract.
log_formatter_fields <- function(..., .logcall = sys.call(), .topcall = sys.call(-1),
                                 .topenv = parent.frame()) {
  # logger passes the call unevaluated; touching `.logcall` itself would log again.
  logcall <- substitute(.logcall)
  args <- list(...)
  arg_names <- names(args)
  if (is.null(arg_names)) arg_names <- rep("", length(args))
  text <- args[!nzchar(arg_names)]
  fields <- args[nzchar(arg_names)]

  plain <- paste(vapply(text, .log_field_value, character(1)), collapse = "")
  message <- if (.log_message_is_literal(logcall)) {
    tryCatch(
      as.character(do.call(glue::glue, c(text, fields, list(.envir = .topenv)), quote = TRUE)),
      error = function(e) plain
    )
  } else {
    plain
  }
  # glue() returns nothing at all when one interpolated value is NULL.
  if (length(message) == 0L) message <- plain

  used <- vapply(
    names(fields),
    function(name) grepl(paste0("{", name, "}"), plain, fixed = TRUE),
    logical(1)
  )
  fields <- fields[!used]
  if (length(fields) > 0L) {
    rendered <- vapply(names(fields), function(name) {
      value <- if (grepl(.LOG_SENSITIVE_FIELD, name, ignore.case = TRUE)) {
        "[REDACTED]"
      } else {
        .log_field_value(fields[[name]])
      }
      paste0(name, "=", value)
    }, character(1))
    message <- paste0(message, " | ", paste(rendered, collapse = ", "))
  }

  gsub("[\r\n]+", " ", message)
}
attr(log_formatter_fields, "generator") <- "log_formatter_fields"

.log_field_value <- function(value) {
  if (is.null(value)) {
    return("NULL")
  }
  if (!is.atomic(value) && !is.language(value)) {
    return(paste0("<", class(value)[[1]], ">"))
  }
  text <- paste(utils::head(as.character(value), 20L), collapse = ",")
  if (nchar(text, type = "chars", allowNA = TRUE) %in% 0:.LOG_FIELD_MAX_CHARS) {
    text
  } else {
    paste0(substr(text, 1L, .LOG_FIELD_MAX_CHARS), "...")
  }
}

# TRUE when the message arguments of a log call consist of string literals only
# (long messages are split with paste0()).
.log_message_is_literal <- function(logcall) {
  if (!is.call(logcall)) {
    return(FALSE)
  }
  is_literal <- function(expression) {
    if (is.character(expression)) {
      return(TRUE)
    }
    is.call(expression) && is.symbol(expression[[1]]) &&
      as.character(expression[[1]]) %in% c("paste", "paste0") &&
      all(vapply(as.list(expression)[-1], is_literal, logical(1)))
  }
  arguments <- as.list(logcall)[-1]
  argument_names <- names(arguments) %||% rep("", length(arguments))
  messages <- arguments[!nzchar(argument_names)]
  length(messages) > 0L && all(vapply(messages, is_literal, logical(1)))
}

#' Send log messages to the console (`docker logs`) and to a file
#'
#' @param file Log file path. Rotated, because the container may run for months.
configure_api_logging <- function(file) {
  logger::log_formatter(log_formatter_fields)
  logger::log_appender(logger::appender_tee(file, max_bytes = 50 * 1024^2, max_files = 3L))
}
