# api/functions/metadata-refresh.R
#
# Transaction-safe helpers for metadata table refreshes. MySQL TRUNCATE is DDL
# and auto-commits, so refresh paths must use DELETE plus insert inside a real
# transaction when rollback semantics matter.

metadata_with_foreign_key_checks_disabled <- function(conn, work) {
  if (!is.function(work)) {
    stop("work must be a function", call. = FALSE)
  }

  fk_restored <- FALSE
  work_completed <- FALSE

  DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 0")
  on.exit({
    if (!isTRUE(fk_restored)) {
      metadata_restore_foreign_key_checks(
        conn,
        "metadata refresh cleanup",
        fail_on_error = isTRUE(work_completed)
      )
    }
  }, add = TRUE)

  result <- work()
  work_completed <- TRUE

  metadata_restore_foreign_key_checks(conn, "metadata refresh", fail_on_error = TRUE)
  fk_restored <- TRUE

  result
}

metadata_log_foreign_key_restore_failure <- function(message) {
  if (exists("log_warn", mode = "function")) {
    tryCatch(
      base::get("log_warn", mode = "function")(message),
      error = function(e) warning(message, call. = FALSE)
    )
  } else {
    warning(message, call. = FALSE)
  }

  invisible(NULL)
}

metadata_restore_foreign_key_checks <- function(conn,
                                                context,
                                                fail_on_error = TRUE) {
  tryCatch(
    {
      DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 1")
      invisible(TRUE)
    },
    error = function(e) {
      message <- sprintf(
        "Failed to restore FOREIGN_KEY_CHECKS after %s: %s",
        context,
        conditionMessage(e)
      )
      metadata_log_foreign_key_restore_failure(message)
      if (isTRUE(fail_on_error)) {
        stop(message, call. = FALSE)
      }
      invisible(FALSE)
    }
  )
}

metadata_apply_ontology_auto_fixes <- function(conn, auto_fixes) {
  if (is.null(auto_fixes) || nrow(auto_fixes) == 0) {
    return(0L)
  }

  # One statement: applied one by one, "A becomes B" and "B becomes C" would move
  # the entities of A to C.
  old <- as.character(auto_fixes$old_version)
  new <- as.character(auto_fixes$new_version)
  DBI::dbExecute(
    conn,
    sprintf(
      paste(
        "UPDATE ndd_entity SET disease_ontology_id_version =",
        "CASE disease_ontology_id_version %s ELSE disease_ontology_id_version END",
        "WHERE disease_ontology_id_version IN (%s)"
      ),
      paste(rep("WHEN ? THEN ?", length(old)), collapse = " "),
      paste(rep("?", length(old)), collapse = ", ")
    ),
    params = as.list(c(rbind(old, new), old))
  )

  length(old)
}

#' Disease rows that ndd_entity references but disease_ontology_set lacks
#' @keywords internal
metadata_orphaned_disease_versions <- function(conn) {
  DBI::dbGetQuery(
    conn,
    paste(
      "SELECT DISTINCT e.disease_ontology_id_version FROM ndd_entity e",
      "LEFT JOIN disease_ontology_set d",
      "ON d.disease_ontology_id_version = e.disease_ontology_id_version",
      "WHERE e.disease_ontology_id_version IS NOT NULL",
      "AND d.disease_ontology_id_version IS NULL"
    )
  )$disease_ontology_id_version
}

#' Replace disease_ontology_set and keep every entity reference intact
#'
#' Foreign key checks are off while the table is replaced, so this function
#' guarantees what the key would: every version id that any entity references
#' (approved or not) still exists afterwards and still stands for the same gene
#' and inheritance. Referenced rows that the update no longer has stay in the
#' table with `is_active = FALSE`.
#'
#' @param conn DBI connection without an open transaction.
#' @param disease_ontology_set_update The new rows.
#' @param auto_fixes Tibble with old_version and new_version; entities move from
#'   the old to the new version id.
#' @return List with auto_fixes_applied and compatibility_rows (rows kept as
#'   inactive).
#' @export
refresh_disease_ontology_set <- function(conn,
                                         disease_ontology_set_update,
                                         auto_fixes = tibble::tibble(
                                           old_version = character(0),
                                           new_version = character(0)
                                         )) {
  metadata_with_foreign_key_checks_disabled(conn, function() {
    DBI::dbWithTransaction(conn, {
      # The locking reads make entities created meanwhile wait for the new set.
      current <- DBI::dbGetQuery(conn, "SELECT * FROM disease_ontology_set FOR UPDATE")
      referenced <- DBI::dbGetQuery(
        conn, "SELECT disease_ontology_id_version FROM ndd_entity FOR SHARE"
      )$disease_ontology_id_version
      orphaned_before <- metadata_orphaned_disease_versions(conn)
      current <- current[
        current$disease_ontology_id_version %in% setdiff(referenced, auto_fixes$old_version), ,
        drop = FALSE
      ]

      position <- match(
        current$disease_ontology_id_version,
        disease_ontology_set_update$disease_ontology_id_version
      )
      repurposed <- !is.na(position) & !ontology_same_meaning(
        current$hgnc_id, current$hpo_mode_of_inheritance_term,
        disease_ontology_set_update$hgnc_id[position],
        disease_ontology_set_update$hpo_mode_of_inheritance_term[position]
      )
      if (any(repurposed)) {
        stop(sprintf(
          paste(
            "Ontology refresh refused: %d version id(s) used by entities would stand for another",
            "gene or inheritance (%s). Nothing was replaced; run the ontology update again."
          ),
          sum(repurposed),
          paste(head(current$disease_ontology_id_version[repurposed], 5), collapse = ", ")
        ), call. = FALSE)
      }
      retained <- current[is.na(position), , drop = FALSE]

      DBI::dbExecute(conn, "DELETE FROM disease_ontology_set")
      if (nrow(disease_ontology_set_update) > 0) {
        DBI::dbAppendTable(conn, "disease_ontology_set", disease_ontology_set_update)
      }
      if (nrow(retained) > 0) {
        retained$is_active <- FALSE
        DBI::dbAppendTable(conn, "disease_ontology_set", retained)
      }
      auto_fixes_applied <- metadata_apply_ontology_auto_fixes(conn, auto_fixes)

      orphaned <- setdiff(metadata_orphaned_disease_versions(conn), orphaned_before)
      if (length(orphaned) > 0) {
        stop(sprintf(
          "Ontology refresh refused: entities would lose their disease (%s). Nothing was replaced.",
          paste(head(orphaned, 5), collapse = ", ")
        ), call. = FALSE)
      }

      list(
        auto_fixes_applied = auto_fixes_applied,
        compatibility_rows = nrow(retained)
      )
    })
  })
}

#' Append only purely-additive ontology rows (no DELETE).
#'
#' Inserts `additive_rows` that are not already present in the live
#' `disease_ontology_set`, inside the FK-checks-disabled transaction wrapper.
#' The anti-join is re-derived against the live table inside the transaction
#' (not a caller snapshot) so a concurrent change or a re-run is a safe no-op
#' rather than a PRIMARY KEY (`disease_ontology_id_version`) violation.
#'
#' @param conn DBI connection.
#' @param additive_rows Tibble of candidate new rows (disease_ontology_set cols).
#' @return Integer count of rows inserted.
#' @export
apply_additive_ontology_terms <- function(conn, additive_rows) {
  if (is.null(additive_rows) || nrow(additive_rows) == 0) {
    return(0L)
  }

  metadata_with_foreign_key_checks_disabled(conn, function() {
    DBI::dbWithTransaction(conn, {
      existing <- DBI::dbGetQuery(
        conn,
        "SELECT disease_ontology_id_version FROM disease_ontology_set"
      )$disease_ontology_id_version

      to_insert <- additive_rows %>%
        dplyr::filter(!(as.character(disease_ontology_id_version) %in% as.character(existing)))

      # Terminal expression, NOT return(): a return() inside the dbWithTransaction
      # block is a non-local exit out of this function that bypasses
      # dbWithTransaction's commit, leaving the transaction open on `conn`. Benign
      # for the dedicated add_conn used in production (disconnected immediately ->
      # implicit rollback), but this is an @exported helper that may receive a
      # pooled/shared connection, so end the block with a value instead.
      if (nrow(to_insert) == 0) {
        0L
      } else {
        DBI::dbAppendTable(conn, "disease_ontology_set", to_insert)
        nrow(to_insert)
      }
    })
  })
}
