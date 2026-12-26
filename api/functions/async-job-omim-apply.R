# api/functions/async-job-omim-apply.R
# OMIM-apply helpers extracted from async-job-handlers.R (#470).

#' What the ontology handlers need to know about the live database.
#'
#' Read by the worker when it needs it, never taken from the job payload: the
#' queue can hold a job for a long time.
#'
#' @return List with `current` (disease_ontology_set), `entities` (version id and
#'   key columns of ALL entities) and `visible_entities` (entity_id and version id of the
#'   entities in ndd_entity_view).
#' @keywords internal
.async_job_ontology_state <- function() {
  conn <- async_job_db_connect()
  on.exit(DBI::dbDisconnect(conn), add = TRUE)
  list(
    current = DBI::dbGetQuery(conn, "SELECT * FROM disease_ontology_set"),
    entities = DBI::dbGetQuery(
      conn,
      "SELECT entity_id, disease_ontology_id_version, hgnc_id, hpo_mode_of_inheritance_term,
              ndd_phenotype FROM ndd_entity"
    ),
    visible_entities = DBI::dbGetQuery(
      conn, "SELECT entity_id, disease_ontology_id_version FROM ndd_entity_view"
    )
  )
}

.async_job_omim_db_write <- function(disease_ontology_set_update, safeguard) {
  # Resolve DB creds from the worker runtime config at run time (#535 S2b),
  # never from the job payload.
  sysndd_db <- async_job_db_connect()
  on.exit(DBI::dbDisconnect(sysndd_db), add = TRUE)

  refresh_result <- refresh_disease_ontology_set(
    conn = sysndd_db,
    disease_ontology_set_update = disease_ontology_set_update,
    auto_fixes = safeguard$auto_fixes
  )

  # Correction #2: the disease set changed, so rebuild the cross-ontology
  # mappings (best-effort; never fails the ontology refresh).
  .async_job_chain_ontology_mapping_refresh()

  refresh_result
}

#' Best-effort additive apply of brand-new OMIM terms on a blocked update (#470).
#'
#' Inserts only entity-unreferenced new terms (zero-risk) even though critical
#' changes gate the full apply. Never throws — an insert failure is logged and
#' reported as `additive_applied = 0` with `additive_error` set, so a blocked
#' result is never turned into a job failure.
#' @return list(applied = <integer>, error = <character or NULL>)
apply_additive_terms_on_block <- function(disease_ontology_set_current, disease_ontology_set_update) {
  additive_applied <- 0L
  additive_error <- NULL
  tryCatch(
    {
      additive_rows <- extract_additive_ontology_terms(
        disease_ontology_set_update,
        disease_ontology_set_current
      )
      if (nrow(additive_rows) > 0) {
        add_conn <- async_job_db_connect()
        on.exit(tryCatch(DBI::dbDisconnect(add_conn), error = function(e) NULL), add = TRUE)
        additive_applied <- apply_additive_ontology_terms(add_conn, additive_rows)
        if (additive_applied > 0) {
          .async_job_chain_ontology_mapping_refresh()
        }
      }
    },
    error = function(e) {
      additive_error <<- conditionMessage(e)
      message(sprintf("[omim-additive] additive apply failed (non-fatal): %s", additive_error))
    }
  )
  list(applied = additive_applied, error = additive_error)
}

#' What a curator should look at after an ontology update.
#'
#' @param accepted `accepted` of `identify_critical_ontology_changes()`.
#' @return List of result fields. Never throws: the update itself is done.
#' @keywords internal
.async_job_ontology_review_fields <- function(accepted = NULL) {
  as_records <- function(rows) purrr::transpose(as.list(rows))
  conflicts <- tryCatch(
    {
      conn <- async_job_db_connect()
      on.exit(DBI::dbDisconnect(conn), add = TRUE)
      ontology_entity_conflicts(conn)
    },
    error = function(e) {
      message(sprintf("[ontology-conflicts] report failed (non-fatal): %s", conditionMessage(e)))
      NULL
    }
  )
  open <- if (is.null(accepted)) NULL else accepted[c(
    "disease_ontology_id_version", "disease_ontology_name", "hgnc_id",
    "hpo_mode_of_inheritance_term", "reason"
  )]
  list(
    accepted_open_count = nrow(open) %||% 0L,
    accepted_open_entities = as_records(open),
    # NA: the report could not be made. The list is capped, the script is not.
    conflicting_entity_count = nrow(conflicts) %||% NA_integer_,
    conflicting_entities = as_records(utils::head(conflicts, 200))
  )
}
