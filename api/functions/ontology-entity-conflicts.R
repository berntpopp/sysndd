# functions/ontology-entity-conflicts.R
#
# Entities whose own gene or inheritance contradicts the disease row they point
# to. Earlier ontology updates numbered the rows of a disease by position, so an
# id like OMIM:123456_1 could silently change to another gene. The version ids
# are stable now, but references that had already shifted look like any other
# reference; the entity's own gene and inheritance are the only trace.
#
# Read-only: nothing here changes an entity. A curator decides, or an operator
# runs scripts/repair-entity-disease-versions.R.

#' Find entities that contradict their disease row, and the row they may mean
#'
#' A gene or inheritance that is missing on either side is no contradiction.
#' Curators may choose another inheritance than OMIM on purpose, so a conflict in
#' inheritance alone is weaker evidence than one in the gene.
#'
#' @param conn DBI connection.
#' @return Data frame, one row per active entity in conflict: entity_id, hgnc_id,
#'   symbol, hpo_mode_of_inheritance_term, disease_ontology_id_version,
#'   disease_ontology_name, disease_hgnc_id, disease_symbol, disease_inheritance,
#'   conflict ("gene", "inheritance", "gene and inheritance"), suggested_version
#'   (NA when there is none) and suggestion: "found"; "none", no row of this
#'   disease has the entity's gene and inheritance; "ambiguous", several have;
#'   "duplicate", another entity is already there.
ontology_entity_conflicts <- function(conn) {
  conflicts <- DBI::dbGetQuery(conn, "
    SELECT e.entity_id, e.hgnc_id, g.symbol, e.hpo_mode_of_inheritance_term, e.ndd_phenotype,
           e.disease_ontology_id_version, d.disease_ontology_id, d.disease_ontology_name,
           d.hgnc_id AS disease_hgnc_id, dg.symbol AS disease_symbol,
           d.hpo_mode_of_inheritance_term AS disease_inheritance
      FROM ndd_entity e
      JOIN disease_ontology_set d ON d.disease_ontology_id_version = e.disease_ontology_id_version
      LEFT JOIN non_alt_loci_set g ON g.hgnc_id = e.hgnc_id
      LEFT JOIN non_alt_loci_set dg ON dg.hgnc_id = d.hgnc_id
     WHERE e.is_active = 1
       AND (d.hgnc_id <> e.hgnc_id
            OR d.hpo_mode_of_inheritance_term <> e.hpo_mode_of_inheritance_term)
     ORDER BY e.entity_id")
  rows <- DBI::dbGetQuery(conn, "
    SELECT disease_ontology_id_version, disease_ontology_id, hgnc_id, hpo_mode_of_inheritance_term
      FROM disease_ontology_set WHERE is_active = 1 AND hgnc_id IS NOT NULL")
  entities <- DBI::dbGetQuery(conn, "
    SELECT hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version, ndd_phenotype
      FROM ndd_entity")

  differs <- function(a, b) !is.na(a) & !is.na(b) & a != b
  gene <- differs(conflicts$hgnc_id, conflicts$disease_hgnc_id)
  mode <- differs(conflicts$hpo_mode_of_inheritance_term, conflicts$disease_inheritance)
  conflicts$conflict <- ifelse(gene & mode, "gene and inheritance", ifelse(gene, "gene", "inheritance"))

  meaning <- function(x) paste(x$disease_ontology_id, x$hgnc_id, x$hpo_mode_of_inheritance_term, sep = "\r")
  candidates <- split(as.character(rows$disease_ontology_id_version), meaning(rows))[meaning(conflicts)]
  found <- lengths(candidates) == 1
  suggested <- rep(NA_character_, nrow(conflicts))
  suggested[found] <- unlist(candidates[found], use.names = FALSE)

  # The key of ndd_entity allows one entity per gene, inheritance, disease and
  # NDD status.
  place <- function(x, version) {
    paste(x$hgnc_id, x$hpo_mode_of_inheritance_term, version, x$ndd_phenotype, sep = "\r")
  }
  target <- place(conflicts, suggested)
  taken <- found & (target %in% place(entities, entities$disease_ontology_id_version) |
                      duplicated(target) | duplicated(target, fromLast = TRUE))

  conflicts$suggested_version <- ifelse(taken, NA_character_, suggested)
  conflicts$suggestion <- ifelse(
    taken, "duplicate", ifelse(found, "found", ifelse(lengths(candidates) > 1, "ambiguous", "none"))
  )
  conflicts[setdiff(names(conflicts), c("ndd_phenotype", "disease_ontology_id"))]
}

#' Move entities to their suggested disease rows, in one transaction
#'
#' Only for the operator script; the update job never calls it.
#'
#' @param conn DBI connection without an open transaction.
#' @param conflicts Rows of `ontology_entity_conflicts()` to change; rows without
#'   a suggested version are left alone.
#' @return `conflicts` with a column action: "moved", "changed_meanwhile" (the
#'   entity no longer has the version that was read) or "kept".
ontology_apply_suggested_versions <- function(conn, conflicts) {
  conflicts$action <- rep("kept", nrow(conflicts))
  DBI::dbWithTransaction(conn, {
    for (i in which(!is.na(conflicts$suggested_version))) {
      affected <- DBI::dbExecute(
        conn,
        "UPDATE ndd_entity SET disease_ontology_id_version = ?
          WHERE entity_id = ? AND disease_ontology_id_version = ?
            AND hgnc_id = ? AND hpo_mode_of_inheritance_term = ?",
        params = list(
          conflicts$suggested_version[[i]], conflicts$entity_id[[i]],
          conflicts$disease_ontology_id_version[[i]], conflicts$hgnc_id[[i]],
          conflicts$hpo_mode_of_inheritance_term[[i]]
        )
      )
      conflicts$action[[i]] <- if (affected == 1) "moved" else "changed_meanwhile"
    }
  })
  conflicts
}
