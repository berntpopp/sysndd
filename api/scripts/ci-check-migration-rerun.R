#!/usr/bin/env Rscript
#
# Prove that every migration can be started again after a crash.
#
# WHY THIS EXISTS
# ---------------
# MySQL commits each DDL statement on its own, and the runner records a
# migration only after its last statement. If the API stops between two
# statements, the next start runs the same file from its first statement again.
# A plain ADD COLUMN or CREATE TABLE then fails, and the API restarts forever
# until an operator repairs the schema by hand.
#
# WHAT IT DOES
# ------------
# 1. Applies every migration once, in order, to one scratch database.
# 2. Applies every migration to a second one, stopping after statement 1, then
#    after statement 2, and so on, each time on a new connection and starting
#    from the first statement again.
# 3. Requires both databases to have the same tables, views, routines and row
#    counts.
# 4. Seeds duplicate live statuses and reviews before migration 062 and checks
#    which rows it keeps, with a crash after each of its statements.
#
# It creates and drops the databases <MYSQL_DATABASE>_rerun_{once,crash,repair},
# so MYSQL_USER must be allowed to create databases. Takes about half a minute.
#
# Usage (from api/):
#   MYSQL_HOST=127.0.0.1 MYSQL_USER=root MYSQL_PASSWORD=root \
#     Rscript scripts/ci-check-migration-rerun.R

suppressMessages({
  library(DBI)
  library(RMariaDB)
})

source("functions/logging-functions.R")
source("functions/db-helpers.R")
source("functions/migration-runner.R")

connect <- function(dbname = NULL) {
  DBI::dbConnect(
    RMariaDB::MariaDB(),
    dbname = dbname,
    host = Sys.getenv("MYSQL_HOST", "127.0.0.1"),
    port = as.integer(Sys.getenv("MYSQL_PORT", "3306")),
    user = Sys.getenv("MYSQL_USER", "root"),
    password = Sys.getenv("MYSQL_PASSWORD", "")
  )
}

with_connection <- function(dbname, code) {
  conn <- connect(dbname)
  on.exit(DBI::dbDisconnect(conn), add = TRUE)
  code(conn)
}

recreate_database <- function(dbname) {
  with_connection(NULL, function(conn) {
    DBI::dbExecute(conn, sprintf("DROP DATABASE IF EXISTS `%s`", dbname), immediate = TRUE)
    DBI::dbExecute(conn, sprintf(
      "CREATE DATABASE `%s` CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci", dbname
    ), immediate = TRUE)
  })
}

drop_database <- function(dbname) {
  with_connection(NULL, function(conn) {
    DBI::dbExecute(conn, sprintf("DROP DATABASE IF EXISTS `%s`", dbname), immediate = TRUE)
  })
}

# Disconnecting after the last statement is what a crash looks like to MySQL: an
# open transaction is rolled back, completed DDL stays.
run_statements <- function(dbname, statements) {
  with_connection(dbname, function(conn) {
    for (statement in statements) DBI::dbExecute(conn, statement, immediate = TRUE)
  })
}

# A crash after a session-only statement (SET, PREPARE, ...) leaves the same
# database behind as a crash before it, so only the other points are tried.
changes_database <- function(statements) {
  code <- gsub("(?m)^\\s*--.*$", "", statements, perl = TRUE)
  !grepl("^(SET|SELECT|PREPARE|DEALLOCATE|START TRANSACTION)\\b", trimws(code), ignore.case = TRUE)
}

apply_with_crashes <- function(dbname, file, statements) {
  for (stop_after in which(changes_database(statements))) {
    tryCatch(
      run_statements(dbname, statements[seq_len(stop_after)]),
      error = function(e) {
        stop(sprintf(
          "%s cannot be started again after a crash (failed on the run up to statement %d of %d): %s",
          file, stop_after, length(statements), conditionMessage(e)
        ), call. = FALSE)
      }
    )
  }
  # The last statement may have run without the runner recording the file.
  run_statements(dbname, statements)
}

describe_schema <- function(dbname) {
  with_connection(dbname, function(conn) {
    objects <- DBI::dbGetQuery(conn, "SHOW FULL TABLES")
    names(objects) <- c("name", "type")
    described <- lapply(seq_len(nrow(objects)), function(i) {
      quoted <- sprintf("`%s`", objects$name[[i]])
      ddl <- DBI::dbGetQuery(conn, paste("SHOW CREATE TABLE", quoted))[[2]]
      ddl <- gsub(sprintf("`%s`.", dbname), "", ddl, fixed = TRUE)
      ddl <- gsub(" AUTO_INCREMENT=[0-9]+", "", ddl)
      rows <- if (identical(objects$type[[i]], "VIEW")) {
        NA_real_
      } else {
        as.numeric(DBI::dbGetQuery(conn, paste("SELECT COUNT(*) AS n FROM", quoted))$n)
      }
      list(ddl = ddl, rows = rows)
    })
    names(described) <- objects$name
    routines <- DBI::dbGetQuery(
      conn,
      "SELECT ROUTINE_NAME AS name FROM information_schema.ROUTINES
        WHERE ROUTINE_SCHEMA = DATABASE() ORDER BY ROUTINE_NAME"
    )$name
    c(described, list(`routines` = routines))
  })
}

compare_schemas <- function(expected, actual) {
  objects <- union(names(expected), names(actual))
  different <- objects[!vapply(objects, function(name) {
    identical(expected[[name]], actual[[name]])
  }, logical(1))]
  if (length(different) > 0L) {
    stop(sprintf(
      "Restarted migrations end in a different schema or row count for: %s",
      paste(different, collapse = ", ")
    ), call. = FALSE)
  }
}

seed_duplicate_curation <- function(dbname) {
  run_statements(dbname, c(
    "SET FOREIGN_KEY_CHECKS = 0",
    # Entity 1 has three live statuses and one pending. Entity 2 is clean.
    # Entity 3 has history only.
    "INSERT INTO ndd_entity_status (status_id, entity_id, status_user_id, is_active, status_approved)
     VALUES (1, 1, 1, 1, 1), (2, 1, 1, 1, 1), (3, 1, 1, 1, 1), (4, 1, 1, 1, 0),
            (5, 2, 1, 1, 1), (6, 3, 1, 0, 1), (7, 3, 1, 0, 1)",
    # Entity 1 has two live reviews and a newer pending one.
    "INSERT INTO ndd_entity_review (review_id, entity_id, review_user_id, is_primary, review_approved)
     VALUES (1, 1, 1, 1, 1), (2, 1, 1, 1, 1), (3, 1, 1, 1, 0), (4, 2, 1, 1, 1)"
  ))
}

check_duplicate_repair <- function(dbname) {
  with_connection(dbname, function(conn) {
    ids <- function(sql) as.integer(DBI::dbGetQuery(conn, sql)[[1]])
    stopifnot(
      "the newest live status is kept, pending and other entities are untouched" = identical(
        ids("SELECT status_id FROM ndd_entity_status WHERE is_active = 1 ORDER BY 1"), 3:5
      ),
      "the newest live review is kept, pending and other entities are untouched" = identical(
        ids("SELECT review_id FROM ndd_entity_review WHERE is_primary = 1 ORDER BY 1"), 2:4
      ),
      "no row is deleted" = identical(
        ids("SELECT (SELECT COUNT(*) FROM ndd_entity_status) + (SELECT COUNT(*) FROM ndd_entity_review)"),
        11L
      )
    )
    log <- DBI::dbGetQuery(conn, "SELECT CONCAT_WS(':', table_name, row_id, entity_id, kept_row_id, cleared_flag)
      FROM curation_uniqueness_repair_log ORDER BY table_name, row_id")[[1]]
    stopifnot("every cleared row is recorded once" = identical(log, c(
      "ndd_entity_review:1:1:2:is_primary",
      "ndd_entity_status:1:1:3:is_active",
      "ndd_entity_status:2:1:3:is_active"
    )))
  })
}

main <- function() {
  migrations_dir <- Filter(dir.exists, c("db/migrations", "../db/migrations"))[[1]]
  files <- sort(list.files(migrations_dir, pattern = "[.]sql$"))
  if (length(files) == 0L) stop("No migrations found in ", migrations_dir, call. = FALSE)
  statements <- lapply(file.path(migrations_dir, files), function(path) {
    split_sql_statements(paste(readLines(path, warn = FALSE), collapse = "\n"))
  })
  names(statements) <- files

  prefix <- paste0(Sys.getenv("MYSQL_DATABASE", "sysndd_test"), "_rerun_")
  databases <- paste0(prefix, c("once", "crash", "repair"))
  on.exit(for (dbname in databases) drop_database(dbname), add = TRUE)
  for (dbname in databases) recreate_database(dbname)

  repair <- "062_curation_uniqueness_guard.sql"
  for (file in files) {
    run_statements(databases[[1]], statements[[file]])
    apply_with_crashes(databases[[2]], file, statements[[file]])
    if (file < repair) run_statements(databases[[3]], statements[[file]])
  }
  compare_schemas(describe_schema(databases[[1]]), describe_schema(databases[[2]]))
  cat(sprintf(
    "OK: %d migrations (%d statements) can be started again from any point.\n",
    length(files), sum(lengths(statements))
  ))

  seed_duplicate_curation(databases[[3]])
  apply_with_crashes(databases[[3]], repair, statements[[repair]])
  check_duplicate_repair(databases[[3]])
  cat("OK: migration 062 repairs duplicate live statuses and reviews.\n")
}

if (sys.nframe() == 0L) main()
