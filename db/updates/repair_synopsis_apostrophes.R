#!/usr/bin/env Rscript
# repair_synopsis_apostrophes.R
#
# One-off operator script. The API used to double every apostrophe in a synopsis
# on every save ("Patient's" -> "Patient''s" -> "Patient''''s"), and nothing
# undid it, so the doubled text is public. The API no longer does this; this
# script repairs the rows it left behind.
#
# WHAT COUNTS AS DAMAGED
#   A doubled save leaves only runs of 2, 4, 8, ... apostrophes. A row where
#   EVERY run has such a length is "repair": each run becomes one apostrophe.
#   A row that also has a single apostrophe, or a run of 3, 5, 6, ..., was edited
#   by something else as well. It is "ambiguous": reported, never changed. Fix
#   those in the curation UI.
#
# WHAT IT CANNOT KNOW
#   A curator may have typed '' on purpose (as a quotation mark). The report
#   shows before and after for every row; pass such rows to --exclude.
#
# SAFE BY DEFAULT
#   Without --apply nothing is written. With --apply all rows are updated in one
#   transaction, and a row that was edited since it was read is skipped. Only the
#   text changes: approval state, dates and authors stay as they are. Running it
#   twice is harmless, because a repaired row has single apostrophes.
#
# Usage, in a running API container (uses its /app/config.yml):
#   docker cp db/updates/repair_synopsis_apostrophes.R <api-container>:/tmp/repair.R
#   docker exec -w /app <api-container> Rscript /tmp/repair.R --report=/tmp/dry.csv
#   docker exec -w /app <api-container> Rscript /tmp/repair.R --apply --exclude=12,345 --report=/tmp/applied.csv
# Elsewhere, set MYSQL_HOST, MYSQL_PORT, MYSQL_DATABASE, MYSQL_USER and
# MYSQL_PASSWORD.
#
# Deploy the fixed API first, or new saves damage repaired rows again. Back up
# the database before --apply. Then clear the API cache (make cache-clear).

#' Lengths of all runs of apostrophes in one text
apostrophe_run_lengths <- function(text) {
  runs <- regmatches(text, gregexpr("'+", text))[[1L]]
  nchar(runs)
}

#' "repair", "ambiguous" or "ok" for each text, see the file header
classify_synopsis <- function(texts) {
  vapply(texts, function(text) {
    if (is.na(text)) return("ok")
    runs <- apostrophe_run_lengths(text)
    if (length(runs) == 0L || all(runs == 1L)) return("ok")
    if (all(runs >= 2L & log2(runs) %% 1 == 0)) "repair" else "ambiguous"
  }, character(1), USE.NAMES = FALSE)
}

#' Collapse every run of apostrophes to one
repair_synopsis <- function(texts) {
  gsub("'+", "'", texts)
}

#' Read all synopses with doubled apostrophes and plan the repair
#'
#' @param con DBI connection.
#' @param only,exclude Integer review ids to restrict to / to leave alone.
#' @return Data frame: review_id, entity_id, is_primary, review_approved, action
#'   (repair, ambiguous, excluded), before, after.
plan_synopsis_repair <- function(con, only = integer(), exclude = integer()) {
  rows <- DBI::dbGetQuery(con, "
    SELECT review_id, entity_id, is_primary, review_approved, synopsis
      FROM ndd_entity_review
     WHERE synopsis LIKE '%''''%'
     ORDER BY review_id")
  if (length(only) > 0L) rows <- rows[rows$review_id %in% only, , drop = FALSE]

  action <- classify_synopsis(rows$synopsis)
  action[rows$review_id %in% exclude] <- "excluded"
  data.frame(
    review_id = rows$review_id,
    entity_id = rows$entity_id,
    is_primary = rows$is_primary,
    review_approved = rows$review_approved,
    action = action,
    before = rows$synopsis,
    after = ifelse(action == "repair", repair_synopsis(rows$synopsis), rows$synopsis),
    stringsAsFactors = FALSE
  )
}

#' Write the planned repairs in one transaction
#'
#' @param con DBI connection.
#' @param plan Result of plan_synopsis_repair().
#' @return The plan with `action` "repaired", or "changed_meanwhile" for a row that
#'   no longer has the text that was read.
apply_synopsis_repair <- function(con, plan) {
  DBI::dbWithTransaction(con, {
    for (i in which(plan$action == "repair")) {
      affected <- DBI::dbExecute(
        con,
        "UPDATE ndd_entity_review SET synopsis = ? WHERE review_id = ? AND BINARY synopsis = ?",
        params = list(plan$after[[i]], plan$review_id[[i]], plan$before[[i]])
      )
      plan$action[[i]] <- if (affected == 1L) "repaired" else "changed_meanwhile"
    }
  })
  plan
}

#' MYSQL_* when set, else the API's own config.yml in the working directory
connect_database <- function() {
  settings <- if (nzchar(Sys.getenv("MYSQL_HOST"))) {
    list(
      host = Sys.getenv("MYSQL_HOST"),
      port = Sys.getenv("MYSQL_PORT", "3306"),
      dbname = Sys.getenv("MYSQL_DATABASE", "sysndd_db"),
      user = Sys.getenv("MYSQL_USER"),
      password = Sys.getenv("MYSQL_PASSWORD")
    )
  } else if (file.exists("config.yml")) {
    # Same choice as start_sysndd_api.R, which sets it for its own process only.
    config::get(switch(tolower(Sys.getenv("ENVIRONMENT", "local")),
      production = "sysndd_db", development = "sysndd_db_dev", "sysndd_db_local"
    ))
  } else {
    stop("Set MYSQL_HOST or run in the directory of the API's config.yml", call. = FALSE)
  }
  DBI::dbConnect(
    RMariaDB::MariaDB(),
    host = settings$host,
    port = as.integer(settings$port),
    dbname = settings$dbname,
    user = settings$user,
    password = settings$password
  )
}

main <- function(args = commandArgs(trailingOnly = TRUE)) {
  usage <- paste(
    "Usage: Rscript db/updates/repair_synopsis_apostrophes.R",
    "[--apply] [--only=ID,ID] [--exclude=ID,ID] [--report=FILE.csv]"
  )
  if ("--help" %in% args) {
    cat(usage, "\n")
    return(invisible(NULL))
  }
  # "--only=" without a value is refused too: it must not mean "every row".
  unknown <- args[!grepl("^--(apply$|(only|exclude|report)=.)", args)]
  if (length(unknown) > 0L) {
    stop("Unknown argument: ", paste(unknown, collapse = " "), "\n", usage, call. = FALSE)
  }
  option <- function(name) {
    value <- grep(paste0("^--", name, "="), args, value = TRUE)
    if (length(value) > 0L) sub("^[^=]*=", "", value[[1L]]) else ""
  }
  ids <- function(name) {
    text <- strsplit(option(name), ",", fixed = TRUE)[[1L]]
    values <- suppressWarnings(as.integer(text))
    if (anyNA(values)) stop("--", name, " must be a comma-separated list of review ids", call. = FALSE)
    values
  }
  apply_changes <- "--apply" %in% args
  only <- ids("only")
  exclude <- ids("exclude")

  con <- connect_database()
  on.exit(DBI::dbDisconnect(con), add = TRUE)

  plan <- plan_synopsis_repair(con, only = only, exclude = exclude)
  if (apply_changes) plan <- apply_synopsis_repair(con, plan)

  for (i in seq_len(nrow(plan))) {
    cat(sprintf(
      "[%s] review %d, entity %d\n  before: %s\n",
      plan$action[[i]], plan$review_id[[i]], plan$entity_id[[i]], plan$before[[i]]
    ))
    if (plan$action[[i]] %in% c("repair", "repaired")) cat("  after:  ", plan$after[[i]], "\n", sep = "")
  }
  if (nzchar(option("report"))) {
    utils::write.csv(plan, option("report"), row.names = FALSE, fileEncoding = "UTF-8")
  }

  counts <- table(plan$action)
  cat(sprintf(
    "\n%s: %s\n", if (apply_changes) "Applied" else "Dry run, nothing written",
    if (length(counts) > 0L) paste(names(counts), counts, sep = "=", collapse = " ") else "no rows found"
  ))
  invisible(plan)
}

if (sys.nframe() == 0L) {
  main()
}
