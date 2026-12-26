# functions/llm-settings-repository.R
#
# Settings an administrator changes at run time for LLM summaries
# (`llm_settings`, migration 065). They live in the database because the API that
# accepts a change and the workers that generate summaries are separate processes.
#
# Dependencies (sourced before this file): db-helpers.R

#' Read one LLM setting
#'
#' @param key Setting name, e.g. "gemini_model".
#' @return Character value, or NA when it is not set, the process has no
#'   database connection, or the read fails (logged). Callers then use the
#'   configured default, so a database problem never blocks the caller.
#' @export
llm_setting_get <- function(key) {
  has_connection <- base::exists("pool", envir = .GlobalEnv, inherits = FALSE) ||
    base::exists("daemon_db_conn", envir = .GlobalEnv, inherits = FALSE)
  if (!has_connection) {
    return(NA_character_)
  }

  tryCatch(
    {
      row <- db_execute_query(
        "SELECT setting_value FROM llm_settings WHERE setting_key = ?",
        list(key)
      )
      if (nrow(row) == 0L) NA_character_ else as.character(row$setting_value[[1]])
    },
    error = function(e) {
      logger::log_warn("Could not read LLM setting {key}, using the configured default: {conditionMessage(e)}")
      NA_character_
    }
  )
}

#' Remove one LLM setting, so that the configured default applies again
#'
#' @param key Setting name.
#' @return Invisibly NULL. Database errors propagate.
#' @export
llm_setting_delete <- function(key) {
  db_execute_statement("DELETE FROM llm_settings WHERE setting_key = ?", list(key))
  invisible(NULL)
}

#' Store one LLM setting
#'
#' @param key Setting name.
#' @param value Character value.
#' @param updated_by Integer user id of the administrator, or NULL.
#' @return Invisibly NULL. Database errors propagate.
#' @export
llm_setting_set <- function(key, value, updated_by = NULL) {
  updated_by <- if (is.null(updated_by)) NA_integer_ else as.integer(updated_by)
  db_execute_statement(
    "INSERT INTO llm_settings (setting_key, setting_value, updated_by) VALUES (?, ?, ?) AS new
     ON DUPLICATE KEY UPDATE setting_value = new.setting_value, updated_by = new.updated_by",
    list(key, value, updated_by)
  )
  invisible(NULL)
}
