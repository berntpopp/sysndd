#' Backup Functions Module
#'
#' Provides backup file listing and metadata functions.
#' Uses fs package for file system operations.
#'
#' @name backup-functions
#' @author SysNDD Team

## -------------------------------------------------------------------##
# Core Functions
## -------------------------------------------------------------------##

#' List backup files with metadata
#'
#' Returns a tibble of backup files (.sql, .sql.gz) from the backup directory
#' with filename, size, creation date, and placeholder for table count.
#'
#' @param backup_dir Character path to backup directory (default: "/backup")
#'
#' @return Tibble with columns:
#'   - filename: Character - base filename only (not full path)
#'   - size_bytes: Numeric - file size in bytes
#'   - created_at: Character - ISO 8601 UTC timestamp
#'   - table_count: Integer - NA_integer_ (computed separately if needed)
#'
#' @details
#' Uses fs::dir_info() to read file metadata efficiently.
#' Returns empty tibble (same structure) if no backup files found.
#' Results are sorted by created_at descending (newest first).
#'
#' @examples
#' \dontrun{
#' backups <- list_backup_files("/backup")
#' }
#'
#' @export
list_backup_files <- function(backup_dir = "/backup") {
  # Check if directory exists
  if (!fs::dir_exists(backup_dir)) {
    return(tibble::tibble(
      filename = character(0),
      size_bytes = numeric(0),
      created_at = character(0),
      table_count = integer(0)
    ))
  }

  # Get file info for SQL backups (both .sql and .sql.gz)
  files_info <- fs::dir_info(
    backup_dir,
    regexp = "\\.sql(\\.gz)?$"
  )

  # Filter out symlinks (e.g., latest.*.sql.gz convenience links)
  files_info <- files_info[files_info$type != "symlink", ]

  # Handle empty directory
  if (nrow(files_info) == 0) {
    return(tibble::tibble(
      filename = character(0),
      size_bytes = numeric(0),
      created_at = character(0),
      table_count = integer(0)
    ))
  }

  # Transform to API response format
  result <- files_info %>%
    dplyr::select(
      path,
      size,
      modification_time
    ) %>%
    dplyr::mutate(
      filename = basename(path),
      size_bytes = as.numeric(size),
      created_at = format(modification_time, "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
      table_count = NA_integer_
    ) %>%
    dplyr::select(filename, size_bytes, created_at, table_count) %>%
    dplyr::arrange(dplyr::desc(created_at))

  return(result)
}


#' Get backup directory metadata
#'
#' Returns summary statistics for the backup directory including total
#' backup count and cumulative size in bytes.
#'
#' @param backup_dir Character path to backup directory (default: "/backup")
#'
#' @return List with:
#'   - total_count: Integer - number of backup files
#'   - total_size_bytes: Numeric - cumulative size of all backups
#'
#' @details
#' Used for meta field in paginated API responses.
#' Returns count=0, size=0 if directory doesn't exist or is empty.
#'
#' @examples
#' \dontrun{
#' meta <- get_backup_metadata("/backup")
#' # Returns: list(total_count = 42, total_size_bytes = 1048576000)
#' }
#'
#' @export
get_backup_metadata <- function(backup_dir = "/backup") {
  # Check if directory exists
  if (!fs::dir_exists(backup_dir)) {
    return(list(
      total_count = 0L,
      total_size_bytes = 0
    ))
  }

  # Get file info
  files_info <- fs::dir_info(
    backup_dir,
    regexp = "\\.sql(\\.gz)?$"
  )

  # Filter out symlinks (e.g., latest.*.sql.gz convenience links)
  files_info <- files_info[files_info$type != "symlink", ]

  # Handle empty directory
  if (nrow(files_info) == 0) {
    return(list(
      total_count = 0L,
      total_size_bytes = 0
    ))
  }

  # Compute totals
  list(
    total_count = as.integer(nrow(files_info)),
    total_size_bytes = sum(as.numeric(files_info$size))
  )
}


#' Execute mysqldump to create database backup
#'
#' Runs mysqldump binary via system2() to create a SQL dump file.
#' Uses --single-transaction for consistent backup without table locks.
#' Optionally compresses output with gzip and creates a "latest" symlink.
#'
#' @param db_config List with dbname, host, user, password, port
#' @param output_file Character path where backup will be written
#' @param progress_fn Optional progress reporter function created by create_progress_reporter()
#' @param compress Logical - whether to gzip the output file (default: TRUE)
#' @param create_latest_link Logical - whether to create/update latest symlink (default: TRUE)
#'
#' @return List with:
#'   - success: Logical - TRUE if backup succeeded
#'   - file: Character path to backup file (if success=TRUE)
#'   - size_bytes: Numeric file size (if success=TRUE)
#'   - compressed: Logical - whether file was compressed
#'   - error: Character error message (if success=FALSE)
#'
#' @details
#' Uses mysqldump flags:
#' - --single-transaction: Consistent backup for InnoDB
#' - --routines: Include stored procedures and functions
#' - --triggers: Include triggers
#' - --quick: Retrieve rows one at a time (memory efficient)
#'
#' Progress steps reported (if progress_fn provided):
#' - "connecting": Validating database connection
#' - "dumping": Running mysqldump
#' - "compressing": Compressing with gzip (if enabled)
#' - "verifying": Verifying backup file integrity
#' - "linking": Creating latest symlink (if enabled)
#'
#' @examples
#' \dontrun{
#' db_config <- list(
#'   dbname = "sysndd",
#'   host = "mysql",
#'   user = "root",
#'   password = "secret",
#'   port = 3306
#' )
#' result <- execute_mysqldump(db_config, "/backup/manual.sql")
#' }
#'
# ---- Credential-safe MySQL CLI invocation (#535 P1-1) --------------------
# The DB password must never appear in process argv (visible via `ps`) or in a
# `system()` shell string (logged). It is written to a per-invocation MySQL
# option file created fail-closed at mode 0600 and passed via
# `--defaults-extra-file` (which must be the FIRST CLI option).

#' Escape a value for a MySQL option-file double-quoted string.
#' MySQL/MariaDB `[client]` values recognise `\"` and `\\`; quoting also
#' protects `#`, spaces, and `;`.
.backup_optfile_escape <- function(x) {
  gsub('(["\\\\])', "\\\\\\1", as.character(x))
}

#' MySQL `[client]` option-file body carrying ONLY the password (host/user/port
#' stay on the non-secret CLI).
.backup_option_file_content <- function(db_config) {
  paste0("[client]\n", 'password="', .backup_optfile_escape(db_config$password), '"\n')
}

#' Write the option-file body to a mode-0600 tempfile, FAIL-CLOSED: the umask is
#' tightened, the file is created empty, chmod'd 0600, and its mode is verified
#' to carry no group/other bits BEFORE the secret is written. Caller unlinks
#' (use on.exit). Aborts (and unlinks) rather than ever writing a secret to a
#' file whose permissions are not proven 0600.
.backup_write_option_file <- function(db_config) {
  old_umask <- Sys.umask("0077")
  on.exit(Sys.umask(old_umask), add = TRUE)

  path <- tempfile(pattern = "mysql_opt_", fileext = ".cnf")
  if (!isTRUE(file.create(path))) {
    stop("Could not create backup option file", call. = FALSE)
  }
  Sys.chmod(path, mode = "0600", use_umask = FALSE)
  mode <- file.info(path)$mode
  if (is.na(mode) ||
      bitwAnd(as.integer(mode), as.integer(as.octmode("077"))) != 0L) {
    unlink(path)
    stop("Backup option file has unsafe permissions; refusing to write secret", call. = FALSE)
  }
  # If the write partially completes then throws, remove the (possibly
  # partial-secret) file before propagating — the caller's on.exit(unlink) is
  # not yet installed at this point.
  tryCatch(
    writeLines(.backup_option_file_content(db_config), path),
    error = function(e) {
      unlink(path)
      stop(e)
    }
  )
  path
}

#' mysqldump args using an option file; `--defaults-extra-file` MUST be first.
.backup_mysqldump_args <- function(db_config, option_file) {
  c(
    paste0("--defaults-extra-file=", option_file),
    "-h", db_config$host,
    "-P", as.character(as.integer(db_config$port)),
    "-u", db_config$user,
    "--single-transaction",
    "--routines",
    "--triggers",
    "--quick",
    db_config$dbname
  )
}

#' Restore command for `bash -c`, using an option file; no password on
#' the CLI. Every shell token (option file, host, user, dbname, restore file) is
#' shQuote'd. `pipefail` makes the pipeline fail when gunzip fails: without it
#' only mysql's exit status counts, and a damaged archive whose readable part is
#' valid SQL would be reported as a successful restore.
.backup_restore_command <- function(db_config, option_file, restore_file, is_gzipped) {
  base <- sprintf(
    "mysql --defaults-extra-file=%s -h %s -P %s -u %s %s",
    shQuote(option_file),
    shQuote(db_config$host),
    as.character(as.integer(db_config$port)),
    shQuote(db_config$user),
    shQuote(db_config$dbname)
  )
  sprintf("set -o pipefail; %s | %s", .backup_filtered_dump_command(restore_file, is_gzipped), base)
}

#' Check a gzip archive end to end (header, data, CRC and length trailer).
#'
#' @param path Path to the `.gz` file.
#' @return `NULL` when intact, otherwise a one-line reason.
.backup_gzip_problem <- function(path) {
  output <- suppressWarnings(
    system2("gzip", args = c("-t", shQuote(path)), stdout = TRUE, stderr = TRUE)
  )
  status <- attr(output, "status") %||% 0L
  if (status == 0L) {
    return(NULL)
  }
  reason <- paste(trimws(output), collapse = " ")
  if (nzchar(reason)) reason else sprintf("gzip -t exited with code %s", status)
}

#' Check that an uncompressed dump was written to its end.
#'
#' A `.sql` file has no checksum, and a copy that stops between two statements is
#' valid SQL: mysql would replay it and report success with the later tables
#' missing. mysqldump and mariadb-dump both end with a "Dump completed" comment.
#'
#' @param path Path to the `.sql` file.
#' @return `NULL` when complete, otherwise a one-line reason.
.backup_sql_problem <- function(path) {
  con <- file(path, "rb")
  on.exit(close(con))
  seek(con, max(0, file.info(path)$size - 1024))
  # As bytes: the cut may fall inside a multi-byte character.
  end <- readBin(con, "raw", 1024)
  marker <- charToRaw("\n-- Dump completed")
  if (length(grepRaw(marker, c(charToRaw("\n"), end), fixed = TRUE)) > 0) {
    return(NULL)
  }
  "the closing line \"-- Dump completed\" is missing, so the file is probably cut off"
}

#' @export
execute_mysqldump <- function(db_config, output_file, progress_fn = NULL,
                               compress = TRUE, create_latest_link = TRUE) {
  # Helper to report progress (no-op if progress_fn is NULL)
  report <- function(step, message, current = NULL, total = NULL) {
    if (!is.null(progress_fn)) {
      progress_fn(step, message, current, total)
    }
  }

  total_steps <- 3 + as.integer(compress) + as.integer(create_latest_link)
  current_step <- 0

  # Step 1: Report connection/preparation

  current_step <- current_step + 1
  report("connecting", "Preparing database connection...", current_step, total_steps)

  # Password is passed via a mode-0600 option file, never argv (#535 P1-1).
  option_file <- .backup_write_option_file(db_config)
  on.exit(unlink(option_file), add = TRUE)
  args <- .backup_mysqldump_args(db_config, option_file)

  # Step 2: Execute mysqldump
  current_step <- current_step + 1

  report("dumping", sprintf("Running mysqldump for database '%s'...", db_config$dbname),
         current_step, total_steps)

  stderr_file <- tempfile(pattern = "mysqldump_stderr_", fileext = ".txt")
  on.exit(unlink(stderr_file), add = TRUE)

  # Stream the dump straight to disk. Capturing it in R first would hold the
  # whole uncompressed database in the worker's memory.
  status <- suppressWarnings(system2(
    "mysqldump",
    args = args,
    stdout = output_file,
    stderr = stderr_file
  ))

  if (status != 0) {
    stderr_content <- if (file.exists(stderr_file)) {
      paste(readLines(stderr_file, warn = FALSE), collapse = "\n")
    } else {
      "Unknown error"
    }
    # A failed dump leaves a partial file that would be listed as a backup.
    unlink(output_file)
    return(list(
      success = FALSE,
      error = sprintf("mysqldump failed (exit %d): %s", status, stderr_content)
    ))
  }

  # Check if dump file was created and has content
  if (!file.exists(output_file)) {
    return(list(
      success = FALSE,
      error = "mysqldump completed but output file was not created"
    ))
  }

  dump_size <- file.info(output_file)$size
  if (is.na(dump_size) || dump_size == 0) {
    unlink(output_file)
    return(list(
      success = FALSE,
      error = "mysqldump completed but output file is empty"
    ))
  }

  final_file <- output_file
  compressed <- FALSE

  # Step 3 (optional): Compress with gzip
  if (compress) {
    current_step <- current_step + 1
    report("compressing", sprintf("Compressing backup (%.1f MB)...", dump_size / 1024 / 1024),
           current_step, total_steps)

    gzip_result <- system2("gzip", args = c("-f", output_file), stderr = TRUE)
    gzip_status <- attr(gzip_result, "status") %||% 0

    if (gzip_status != 0) {
      # Compression failed but dump succeeded - continue with uncompressed
      message(sprintf("[backup] gzip failed: %s - continuing with uncompressed file",
                      paste(gzip_result, collapse = "\n")))
    } else {
      final_file <- paste0(output_file, ".gz")
      compressed <- TRUE
    }
  }

  # Step 4: Verify backup file
  current_step <- current_step + 1
  report("verifying", "Verifying backup file integrity...", current_step, total_steps)

  if (!file.exists(final_file)) {
    return(list(
      success = FALSE,
      error = sprintf("Backup file not found after processing: %s", final_file)
    ))
  }

  final_size <- file.info(final_file)$size
  if (is.na(final_size) || final_size == 0) {
    return(list(
      success = FALSE,
      error = "Backup file is empty after processing"
    ))
  }

  # Step 5 (optional): Create/update latest symlink
  if (create_latest_link) {
    current_step <- current_step + 1
    report("linking", "Updating 'latest' symlink...", current_step, total_steps)

    backup_dir <- dirname(final_file)
    latest_ext <- if (compressed) ".sql.gz" else ".sql"
    latest_link <- file.path(backup_dir, paste0("latest.", db_config$dbname, latest_ext))

    # Remove existing symlink if present
    if (file.exists(latest_link)) {
      tryCatch(file.remove(latest_link), error = function(e) NULL)
    }

    # Create symlink (use relative path for portability)
    tryCatch({
      file.symlink(basename(final_file), latest_link)
    }, error = function(e) {
      # Symlink failure is non-fatal
      message(sprintf("[backup] Failed to create latest symlink: %s", e$message))
    })
  }

  list(
    success = TRUE,
    file = final_file,
    size_bytes = final_size,
    compressed = compressed
  )
}


#' Execute database restore from backup file
#'
#' Restores a MySQL database from a .sql or .sql.gz backup file.
#' Automatically handles decompression for gzipped files.
#'
#' @param db_config List with dbname, host, user, password, port
#' @param restore_file Character path to backup file to restore
#' @param progress_fn Optional progress reporter function created by create_progress_reporter()
#'
#' @return List with:
#'   - success: Logical - TRUE if restore succeeded
#'   - error: Character error message (if success=FALSE)
#'
#' @details
#' For .sql.gz files: the archive is tested first, then gunzip is piped to mysql
#' in a bash pipeline with `pipefail`.
#' Both kinds go through functions/backup-restore-filter.awk, which makes dumps with
#' generated columns restorable. A dump that it cannot convert is refused first.
#'
#' @examples
#' \dontrun{
#' db_config <- list(
#'   dbname = "sysndd",
#'   host = "mysql",
#'   user = "root",
#'   password = "secret",
#'   port = 3306
#' )
#' result <- execute_restore(db_config, "/backup/backup-2024-01-15.sql.gz")
#' }
#'
#' @export
execute_restore <- function(db_config, restore_file, progress_fn = NULL) {
  # Helper to report progress (no-op if progress_fn is NULL)
  report <- function(step, message, current = NULL, total = NULL) {
    if (!is.null(progress_fn)) {
      progress_fn(step, message, current, total)
    }
  }

  # Validate file exists
  report("validating", "Validating backup file...", 1, 3)

  if (!file.exists(restore_file)) {
    return(list(
      success = FALSE,
      error = sprintf("Backup file not found: %s", restore_file)
    ))
  }

  file_size <- file.info(restore_file)$size
  is_gzipped <- grepl("\\.gz$", restore_file)

  if (!is_gzipped) {
    problem <- .backup_sql_problem(restore_file)
    if (!is.null(problem)) {
      return(list(
        success = FALSE,
        error = sprintf("Backup file is damaged, nothing was restored: %s", problem)
      ))
    }
  }

  report("restoring",
         sprintf("Restoring from %s (%.1f MB)...",
                 basename(restore_file), file_size / 1024 / 1024),
         2, 3)

  # Refuse a damaged archive before the database is touched. The pipeline below
  # would also fail, but only after replaying the readable part of the dump.
  if (is_gzipped) {
    problem <- .backup_gzip_problem(restore_file)
    if (!is.null(problem)) {
      return(list(
        success = FALSE,
        error = sprintf("Backup file is damaged, nothing was restored: %s", problem)
      ))
    }
  }

  problem <- .backup_dump_problem(restore_file, is_gzipped)
  if (!is.null(problem)) {
    return(list(
      success = FALSE,
      error = sprintf("Backup file cannot be restored, nothing was changed: %s", problem)
    ))
  }

  # Password is passed via a mode-0600 option file, never the shell command
  # string (#535 P1-1). Every shell token is shQuote'd.
  option_file <- .backup_write_option_file(db_config)
  on.exit(unlink(option_file), add = TRUE)
  restore_cmd <- .backup_restore_command(db_config, option_file, restore_file, is_gzipped)

  # Execute restore command
  # bash, not system()'s /bin/sh: `pipefail` is not available in every sh.
  output <- suppressWarnings(
    system2("bash", args = c("-c", shQuote(restore_cmd)), stdout = TRUE, stderr = TRUE)
  )
  result <- attr(output, "status") %||% 0L

  if (result != 0) {
    return(list(
      success = FALSE,
      error = paste0(
        sprintf("Restore failed with exit code %d", result), .backup_client_reason(output)
      )
    ))
  }

  report("complete", "Restore completed successfully", 3, 3)

  list(success = TRUE)
}


#' Validate a backup filename for safe filesystem use.
#'
#' Rejects path separators (traversal) and any extension other than
#' `.sql` / `.sql.gz`. Shared by the /download, /delete, and /restore backup
#' endpoints to enforce a consistent filename safety policy.
#'
#' @param filename Character scalar candidate filename.
#' @return TRUE if safe, FALSE otherwise.
#' @export
is_valid_backup_filename <- function(filename) {
  if (is.null(filename) || length(filename) != 1L || is.na(filename) || filename == "") {
    return(FALSE)
  }
  if (grepl("[/\\\\]", filename)) {
    return(FALSE)
  }
  grepl("\\.(sql|sql\\.gz)$", filename)
}
