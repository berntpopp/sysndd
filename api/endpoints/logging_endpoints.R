# api/endpoints/logging_endpoints.R
#
# This file contains all Logging-related endpoints extracted from the original
# sysndd_plumber.R. It follows the Google R Style Guide conventions where
# possible (e.g., two-space indentation, meaningful function names, etc.).
#
# Filtering and paging happen in SQL: functions/logging-query-builders.R and
# functions/logging-repository.R.

#' Parse sort parameter into column and direction
#'
#' @param sort Character, sort spec like "id", "+id" or "-timestamp" (prefix -
#'   means DESC). An unescaped "+" in a URL arrives as a space.
#' @return List with column and direction
parse_sort_param <- function(sort) {
  if (startsWith(sort, "-")) {
    list(column = substring(sort, 2), direction = "DESC")
  } else {
    list(column = sub("^[+ ]", "", sort), direction = "ASC")
  }
}

## -------------------------------------------------------------------##
## Logging section
## -------------------------------------------------------------------##

#* Get Paginated Log Files
#*
#* This endpoint returns paginated log files from the database.
#*
#* # `Details`
#* Reads log entries from the database with database-side filtering.
#* Applies filtering at the SQL level using WHERE clauses, then
#* paginates using cursor-based pagination.
#*
#* Conditions are separated by commas and all apply together:
#* - contains(status,500), contains(request_method,GET),
#*   contains(address,127.0.0.1), contains(host,example.org) (exact match)
#* - contains(path,/api/), and any other column (substring match)
#* - contains(any,text) (substring of path, agent, query or host)
#* - greaterThan(timestamp,2026-01-01), lessThan(timestamp,2026-01-31)
#* Anything else, such as or(...) or an unknown column, is answered with 400.
#*
#* The export (format=xlsx) holds at most 10,000 rows.
#*
#* # `Return`
#* A cursor pagination object with `links`, `meta`, and `data`.
#*
#* @tag logging
#* @serializer json list(na="string")
#*
#* @param sort:str Column to arrange output by. Default "id". Prefix with - for DESC.
#* @param filter:str Comma-separated list of filters to apply.
#* @param fields:str Comma-separated list of output columns.
#* @param page_after:str Cursor after which entries are shown.
#* @param page_size:str Page size in cursor pagination.
#* @param fspec:str Fields to generate field specification for.
#* @param format:str Output format ("json" or "xlsx").
#*
#* @response 200 OK. A cursor pagination object with log entries.
#* @response 400 Bad Request. Invalid filter or sort column.
#* @response 403 Forbidden. If user not Admin.
#* @response 500 Internal server error.
#*
#* @get /
function(req,
         res,
         sort = "id",
         filter = "",
         fields = "",
         page_after = 0,
         page_size = 10,
         fspec = "id,timestamp,address,agent,host,request_method,path,query,post,status,duration,file,modified",
         format = "json") {
  require_role(req, res, "Administrator")

  # Set serializer
  res$serializer <- serializers[[format]]

  # Start time
  start_time <- Sys.time()

  tryCatch(
    {
      # Parse sort parameter to get column and direction
      sort_parts <- parse_sort_param(sort)

      log_pagination_info <- get_logs_page(
        filters = parse_logging_filter(filter),
        sort_column = sort_parts$column,
        sort_direction = sort_parts$direction,
        page_size = if (format == "xlsx") "all" else page_size,
        page_after = page_after
      )

      # Select fields if specified
      if (fields != "") {
        log_pagination_info$data <- select_tibble_fields(log_pagination_info$data, fields, "id")
      }

      # Field specs describe the rows of this page. Not memoised: log pages
      # change constantly and would only fill the shared cache.
      logs_fspec <- NULL
      if (fspec != "") {
        logs_fspec <- generate_tibble_fspec(log_pagination_info$data, fspec)
        logs_fspec$fspec$count_filtered <- logs_fspec$fspec$count
        logs_fspec$fspec$sortable <- logs_fspec$fspec$key %in% LOGGING_ALLOWED_SORT_COLUMNS
      }

      # Compute execution time
      end_time <- Sys.time()
      execution_time <- as.character(paste0(round(end_time - start_time, 2), " secs"))

      # Add meta
      meta <- log_pagination_info$meta %>%
        add_column(
          tibble::as_tibble(list(
            "sort" = sort,
            "filter" = filter,
            "fields" = fields,
            "fspec" = logs_fspec,
            "executionTime" = execution_time
          ))
        )

      # Prepare response
      response <- list(
        links = log_pagination_info$links,
        meta = meta,
        data = log_pagination_info$data
      )

      if (format == "xlsx") {
        creation_date <- strftime(
          as.POSIXlt(Sys.time(), "UTC", "%Y-%m-%dT%H:%M:%S"),
          "%Y-%m-%d_T%H-%M-%S"
        )
        base_filename <- str_replace_all(req$PATH_INFO, "\\/", "_") %>%
          str_replace_all("_api_", "")
        filename <- file.path(paste0(base_filename, "_", creation_date, ".xlsx"))

        bin <- generate_xlsx_bin(response, base_filename)
        as_attachment(bin, filename)
      } else {
        response
      }
    },
    invalid_filter_error = function(e) {
      res$status <- 400
      list(
        error = "INVALID_FILTER",
        error_type = "invalid_filter_error",
        message = e$message
      )
    }
  )
}


#* Delete Log Entries
#*
#* This endpoint deletes log entries from the database.
#*
#* # `Details`
#* Admin only. Can delete all logs or only logs older than a specified number of days.
#* The number has to be given, so that a call without parameters deletes nothing.
#* This action cannot be undone.
#*
#* # `Return`
#* A success message with the count of deleted entries.
#*
#* @tag logging
#* @serializer json list(na="string")
#*
#* @param older_than_days:int Required. Delete only logs older than this many
#*   days; 0 deletes all logs.
#*
#* @response 200 OK. Logs deleted successfully.
#* @response 400 Bad Request. older_than_days is missing or not a whole number >= 0.
#* @response 403 Forbidden. If user not Admin.
#* @response 500 Internal server error.
#*
#* @delete /
function(req, res, older_than_days = NULL) {
  require_role(req, res, "Administrator")

  older_than_days <- suppressWarnings(as.integer(older_than_days))
  if (length(older_than_days) != 1L || is.na(older_than_days) || older_than_days < 0L) {
    stop_for_bad_request("older_than_days is required: a number of days, or 0 for all logs.")
  }

  tryCatch(
    {
      if (older_than_days > 0) {
        # Delete logs older than specified days
        cutoff_date <- Sys.time() - (older_than_days * 24 * 60 * 60)
        cutoff_str <- format(cutoff_date, "%Y-%m-%d %H:%M:%S")

        # Get count of logs to be deleted
        count_result <- db_execute_query(
          "SELECT COUNT(*) as count FROM logging WHERE timestamp < ?",
          list(cutoff_str)
        )
        deleted_count <- count_result$count[1]

        # Delete old logs
        db_execute_statement(
          "DELETE FROM logging WHERE timestamp < ?",
          list(cutoff_str)
        )

        list(
          message = sprintf("Logs older than %d days deleted successfully.", older_than_days),
          deleted_count = deleted_count,
          cutoff_date = cutoff_str
        )
      } else {
        # Delete all logs
        count_result <- db_execute_query(
          "SELECT COUNT(*) as count FROM logging",
          list()
        )
        deleted_count <- count_result$count[1]

        # Delete all logs
        db_execute_statement(
          "DELETE FROM logging",
          list()
        )

        list(
          message = "All logs deleted successfully.",
          deleted_count = deleted_count
        )
      }
    },
    error = function(e) {
      res$status <- 500
      list(error = paste("Failed to delete logs:", e$message))
    }
  )
}
