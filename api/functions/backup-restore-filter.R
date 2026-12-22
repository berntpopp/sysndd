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
.backup_filtered_dump_command <- function(restore_file, is_gzipped) {
  sprintf(
    "%s %s | LC_ALL=C awk -f %s",
    if (is_gzipped) "gunzip -c" else "cat",
    shQuote(restore_file),
    shQuote(.backup_restore_filter_path())
  )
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
