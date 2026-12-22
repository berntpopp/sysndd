#!/usr/bin/env Rscript
# repair-entity-disease-versions.R
#
# Operator script. Lists the entities whose own gene or inheritance contradicts
# the disease row they point to, with the row they probably mean (same disease,
# the entity's gene and inheritance). See functions/ontology-entity-conflicts.R.
#
# Without --apply nothing is written. With --apply every listed entity that has a
# suggested version moves to it, in one transaction; an entity that was edited
# since it was read is skipped. Nothing else about the entity changes.
#
# Not every conflict is an error: a curator may have chosen another inheritance
# than OMIM on purpose. Read the report first and pass such entities to --exclude,
# or name the entities to change with --only. Back up the database before --apply
# and clear the API cache afterwards (make cache-clear).
#
#   docker exec sysndd-api-1 Rscript /app/scripts/repair-entity-disease-versions.R --report=/tmp/dry.csv
#   docker exec sysndd-api-1 Rscript /app/scripts/repair-entity-disease-versions.R --apply --only=12,345
#
# Uses the API's config.yml, or MYSQL_HOST, MYSQL_PORT, MYSQL_DATABASE, MYSQL_USER
# and MYSQL_PASSWORD when MYSQL_HOST is set.

api_dir <- if (dir.exists("/app/functions")) "/app" else "."
source(file.path(api_dir, "functions", "ontology-entity-conflicts.R"))

connect_database <- function() {
  settings <- if (nzchar(Sys.getenv("MYSQL_HOST"))) {
    list(
      host = Sys.getenv("MYSQL_HOST"), port = Sys.getenv("MYSQL_PORT", "3306"),
      dbname = Sys.getenv("MYSQL_DATABASE", "sysndd_db"),
      user = Sys.getenv("MYSQL_USER"), password = Sys.getenv("MYSQL_PASSWORD")
    )
  } else {
    # Same choice as start_sysndd_api.R, which sets it for its own process only.
    config::get(
      switch(tolower(Sys.getenv("ENVIRONMENT", "local")),
        production = "sysndd_db", development = "sysndd_db_dev", "sysndd_db_local"
      ),
      file = file.path(api_dir, "config.yml")
    )
  }
  DBI::dbConnect(
    RMariaDB::MariaDB(),
    host = settings$host, port = as.integer(settings$port), dbname = settings$dbname,
    user = settings$user, password = settings$password
  )
}

main <- function(args = commandArgs(trailingOnly = TRUE)) {
  usage <- "Usage: repair-entity-disease-versions.R [--apply] [--only=ID,ID] [--exclude=ID,ID] [--report=FILE.csv]"
  if ("--help" %in% args) {
    cat(usage, "\n")
    return(invisible(NULL))
  }
  # "--only=" without a value is refused too: it must not mean "every entity".
  unknown <- args[!grepl("^--(apply$|(only|exclude|report)=.)", args)]
  if (length(unknown) > 0) {
    stop("Unknown argument: ", paste(unknown, collapse = " "), "\n", usage, call. = FALSE)
  }
  option <- function(name) {
    value <- grep(paste0("^--", name, "="), args, value = TRUE)
    if (length(value) > 0) sub("^[^=]*=", "", value[[1]]) else ""
  }
  ids <- function(name) {
    values <- suppressWarnings(as.integer(strsplit(option(name), ",", fixed = TRUE)[[1]]))
    if (anyNA(values)) stop("--", name, " must be a comma-separated list of entity ids", call. = FALSE)
    values
  }
  only <- ids("only")
  exclude <- ids("exclude")
  apply_changes <- "--apply" %in% args

  con <- connect_database()
  on.exit(DBI::dbDisconnect(con), add = TRUE)

  report <- ontology_entity_conflicts(con)
  if (length(only) > 0) report <- report[report$entity_id %in% only, , drop = FALSE]
  report <- report[!report$entity_id %in% exclude, , drop = FALSE]
  report <- if (apply_changes) {
    ontology_apply_suggested_versions(con, report)
  } else {
    cbind(report, action = ifelse(is.na(report$suggested_version), "kept", "would_move"))
  }

  for (i in seq_len(nrow(report))) {
    row <- report[i, ]
    cat(sprintf(
      "[%s] entity %d (%s, %s): %s belongs to %s, %s; conflict: %s; suggested: %s\n",
      row$action, row$entity_id, row$symbol, row$hpo_mode_of_inheritance_term,
      row$disease_ontology_id_version, row$disease_symbol, row$disease_inheritance, row$conflict,
      if (is.na(row$suggested_version)) paste0("none (", row$suggestion, ")") else row$suggested_version
    ))
  }
  if (nzchar(option("report"))) {
    utils::write.csv(report, option("report"), row.names = FALSE, fileEncoding = "UTF-8")
  }
  counts <- table(report$action)
  cat(sprintf(
    "\n%s: %s\n", if (apply_changes) "Applied" else "Dry run, nothing written",
    if (length(counts) > 0) paste(names(counts), counts, sep = "=", collapse = " ") else "no conflicts found"
  ))
  invisible(report)
}

if (sys.nframe() == 0L) {
  main()
}
