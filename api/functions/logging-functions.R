# functions/logging-functions.R
#### This file holds logging functions

#' Convert Missing or Empty Values to a Placeholder
#'
#' @description
#' Request headers are optional, so a log field can be NULL (header not sent), NA
#' or empty. All three become "-"; anything else is returned unchanged.
#'
#' @param string A scalar value to be checked for emptiness.
#'
#' @return The original value if it is not empty; otherwise the placeholder "-".
#'
#' @examples
#' convert_empty("") # returns "-"
#' convert_empty(NULL) # returns "-"
#' convert_empty("example") # returns "example"
#'
#' @export
convert_empty <- function(string) {
  if (length(string) == 0L || is.na(string[[1]]) || identical(as.character(string[[1]]), "")) {
    "-"
  } else {
    string
  }
}


#' Log Message to Database
#'
#' @description
#' `log_message_to_db` logs a message to the specified database logging table.
#' This function connects to the database, inserts the log message, and then disconnects.
#' Uses parameterized queries to prevent SQL injection.
#' Note: The post body should already be sanitized before calling this function
#' to prevent sensitive data (passwords, tokens) from being logged.
#'
#' @param address A character string containing the IP address.
#' @param agent A character string containing the user agent.
#' @param host A character string containing the host.
#' @param request_method A character string containing the request method.
#' @param path A character string containing the path.
#' @param query A character string containing the query string.
#' @param post A character string containing the post body (should be pre-sanitized).
#' @param status A character string containing the response status.
#' @param duration A numeric value containing the request duration.
#' @param file A character string containing the log file name.
#' @param modified A POSIXct or character string containing the last modified time.
#'
#' @examples
#' log_message_to_db("127.0.0.1", "user_agent", "localhost", "GET", "/path", "query", "post_body", "200", 0.123, "logfile.log", Sys.time()) # nolint: line_length_linter
#'
#' @export
log_message_to_db <- function(address, agent, host, request_method, path, query, post, status, duration, file, modified) { # nolint: line_length_linter
  tryCatch(
    {
      # Use db_execute_statement for parameterized INSERT
      # nolint start: line_length_linter
      sql <- "INSERT INTO logging (timestamp, address, agent, host, request_method, path, query, post, status, duration, file, modified) VALUES (NOW(), ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)"
      # nolint end

      db_execute_statement(sql, list(
        address,
        agent,
        host,
        request_method,
        path,
        query,
        post,
        status,
        duration,
        file,
        as.character(modified)
      ))
    },
    error = function(e) {
      warning(sprintf("Failed to log message to database: %s", e$message))
    }
  )
}
