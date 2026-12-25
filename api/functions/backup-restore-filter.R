# functions/backup-restore-filter.R
#
# Runs functions/backup-restore-filter.awk between a dump and the mysql client. The
# awk file explains why a dump of this schema cannot be restored without it.

#' Path of the awk program, from the API directory or from tests/testthat.
.backup_restore_filter_path <- function() {
  candidates <- file.path(
    c("functions", "/app/functions", "../../functions"),
    "backup-restore-filter.awk"
  )
  found <- candidates[file.exists(candidates)]
  if (length(found) == 0L) {
    stop("functions/backup-restore-filter.awk is missing; refusing to restore", call. = FALSE)
  }
  normalizePath(found[[1]])
}

#' Shell pipeline that writes the restorable form of a dump to stdout. Run it with
#' `pipefail`.
#'
#' DEFINER clauses are removed: only an account with SET_ANY_DEFINER may create a
#' view for another account, and the application account is not one. The restored
#' views then belong to the account that restores, like those of the migrations.
.backup_filtered_dump_command <- function(restore_file, is_gzipped) {
  sprintf(
    "%s %s | LC_ALL=C awk -v definer=strip -f %s",
    if (is_gzipped) "gunzip -c" else "cat",
    shQuote(restore_file),
    shQuote(.backup_restore_filter_path())
  )
}

#' The database client's own error, ready to append to a message
#'
#' MySQL quotes data in some errors: the value of a duplicate key and the SQL near
#' a syntax error. The message is stored with the job, so both are left out.
#'
#' @param output Character vector, the captured output of the client.
#' @return ": ERROR ..." or an empty string.
.backup_client_reason <- function(output) {
  errors <- grep("^ERROR ", output, value = TRUE)
  if (length(errors) == 0L) {
    return("")
  }
  reason <- sub(" near '.*$", "", db_loggable_message(errors[[1L]]))
  paste0(": ", substr(reason, 1L, 500L))
}

#' Check that the whole dump can be converted, without touching the database.
#'
#' @return `NULL` when the dump is usable, otherwise a one-line reason.
.backup_dump_problem <- function(restore_file, is_gzipped) {
  command <- sprintf(
    "set -o pipefail; %s 2>&1 >/dev/null",
    .backup_filtered_dump_command(restore_file, is_gzipped)
  )
  output <- suppressWarnings(
    system2("bash", args = c("-c", shQuote(command)), stdout = TRUE, stderr = TRUE)
  )
  status <- attr(output, "status") %||% 0L
  if (status == 0L) {
    return(NULL)
  }
  reason <- substr(paste(trimws(output), collapse = " "), 1L, 500L)
  if (nzchar(reason)) reason else sprintf("the restore filter exited with code %s", status)
}
