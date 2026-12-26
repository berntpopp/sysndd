#!/usr/bin/env Rscript
# report-rejected-live-entries.R
#
# Operator script. Lists active entities whose live status or live review was
# rejected and never replaced. It only reads.
#
#   status  The entity is not on the website.
#   review  The entity is on the website without synopsis, phenotypes, variation
#           terms and publications.
#
# Up to release 0.39 a re-review approval with only one part ticked rejected the
# other part, although that part was the published record. A deliberate rejection
# leaves the same trace, so a curator has to decide on every row.
# documentation/09-deployment.qmd, "Entities hidden by a rejected status or
# review", says how to restore one.
#
#   docker exec sysndd-api-1 Rscript /app/scripts/report-rejected-live-entries.R
#   docker exec sysndd-api-1 Rscript /app/scripts/report-rejected-live-entries.R --report=/tmp/rejected.csv
#
# For the database settings see operator-database.R.

api_dir <- if (dir.exists("/app/functions")) "/app" else "."
source(file.path(api_dir, "scripts", "operator-database.R"))

#' Active entities whose live status or review is rejected
#'
#' "Live" is the row that was last published: is_active = 1 for a status,
#' is_primary = 1 for a review. Approving another row clears that flag, so a
#' rejected row that still has it was never replaced. A pending row has no
#' approving_user_id and is in the approval queue already.
#'
#' @param conn DBI connection.
#' @return Data frame, one row per rejected live row: rejected ("status" or
#'   "review"), entity_id, symbol, disease_ontology_name, inheritance, row_id,
#'   row_date, category, synopsis, decided_by, draft_waiting (1 when a newer
#'   draft of the same kind is in the approval queue).
rejected_live_entries <- function(conn) {
  part <- function(kind, table, live, category, synopsis) {
    row <- function(name) paste0(kind, "_", name)
    paste0(
      "SELECT '", kind, "' AS rejected, e.entity_id, g.symbol, d.disease_ontology_name,",
      " moi.hpo_mode_of_inheritance_term_name AS inheritance, x.", row("id"), " AS row_id,",
      " x.", row("date"), " AS row_date, ", category, " AS category, ", synopsis, " AS synopsis,",
      " u.user_name AS decided_by,",
      " EXISTS (SELECT 1 FROM ", table, " p WHERE p.entity_id = x.entity_id",
      " AND p.", row("approved"), " = 0 AND p.approving_user_id IS NULL) AS draft_waiting",
      " FROM ", table, " x",
      " JOIN ndd_entity e ON e.entity_id = x.entity_id AND e.is_active = 1",
      " LEFT JOIN non_alt_loci_set g ON g.hgnc_id = e.hgnc_id",
      " LEFT JOIN disease_ontology_set d",
      " ON d.disease_ontology_id_version = e.disease_ontology_id_version",
      " LEFT JOIN mode_of_inheritance_list moi",
      " ON moi.hpo_mode_of_inheritance_term = e.hpo_mode_of_inheritance_term",
      if (kind == "status") {
        " LEFT JOIN ndd_entity_status_categories_list c ON c.category_id = x.category_id"
      },
      " LEFT JOIN user u ON u.user_id = x.approving_user_id",
      " WHERE x.", live, " = 1 AND x.", row("approved"), " = 0 AND x.approving_user_id IS NOT NULL",
      " AND NOT EXISTS (SELECT 1 FROM ", table, " o WHERE o.entity_id = x.entity_id",
      " AND o.", live, " = 1 AND o.", row("approved"), " = 1)",
      " ORDER BY x.entity_id, x.", row("id")
    )
  }
  rbind(
    DBI::dbGetQuery(conn, part("status", "ndd_entity_status", "is_active", "c.category", "NULL")),
    DBI::dbGetQuery(conn, part("review", "ndd_entity_review", "is_primary", "NULL", "x.synopsis"))
  )
}

main <- function(args = commandArgs(trailingOnly = TRUE)) {
  usage <- "Usage: report-rejected-live-entries.R [--report=FILE.csv]"
  if ("--help" %in% args) {
    cat(usage, "\n")
    return(invisible(NULL))
  }
  unknown <- args[!grepl("^--report=.", args)]
  if (length(unknown) > 0) {
    stop("Unknown argument: ", paste(unknown, collapse = " "), "\n", usage, call. = FALSE)
  }

  con <- connect_database()
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  report <- rejected_live_entries(con)

  for (i in seq_len(nrow(report))) {
    row <- report[i, ]
    cat(sprintf(
      "[%s] entity %d (%s, %s, %s): %s_id %d%s of %s, rejected by %s%s\n",
      row$rejected, as.integer(row$entity_id), row$symbol, row$disease_ontology_name, row$inheritance,
      row$rejected, as.integer(row$row_id),
      if (is.na(row$category)) "" else paste0(" (", row$category, ")"),
      format(row$row_date, "%Y-%m-%d"), row$decided_by,
      if (row$draft_waiting == 1) "; a newer draft waits for approval" else ""
    ))
  }
  if (length(args) > 0) {
    utils::write.csv(report, sub("^--report=", "", args[[1]]), row.names = FALSE, na = "", fileEncoding = "UTF-8")
  }
  cat(sprintf(
    "\n%d entities not on the website, %d shown without their review. Nothing was changed.\n",
    length(unique(report$entity_id[report$rejected == "status"])),
    length(unique(report$entity_id[report$rejected == "review"]))
  ))
  invisible(report)
}

if (sys.nframe() == 0L) {
  main()
}
