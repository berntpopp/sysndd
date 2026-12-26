# functions/entity-repository.R
#
# Entity domain repository - database operations for the ndd_entity table.
# All functions use parameterized queries via db-helpers.R for SQL injection prevention.
#
# Functions:
# - entity_create: Create new entity
# - entity_deactivate: Deactivate entity (set is_active = 0)
# - entity_reactivate: Undo a deactivation

library(tibble)
library(dplyr)
library(rlang)

#' Create new entity
#'
#' Validates required fields and creates a new entity record.
#' On validation failure, throws entity_validation_error with missing_fields attribute.
#'
#' @param entity_data List or data frame with entity fields:
#'   - hgnc_id (required)
#'   - hpo_mode_of_inheritance_term (required)
#'   - disease_ontology_id_version (required)
#'   - ndd_phenotype (required)
#'   - entry_user_id (required)
#'   - is_active (optional, defaults to 1; set to 0 for pending approval)
#'
#' @return Integer entity_id of the newly created entity
#'
#' @examples
#' \dontrun{
#' entity_id <- entity_create(list(
#'   hgnc_id = 1234,
#'   hpo_mode_of_inheritance_term = "HP:0000006",
#'   disease_ontology_id_version = "ORDO:123",
#'   ndd_phenotype = "Intellectual disability",
#'   entry_user_id = 10
#' ))
#' }
#'
#' @export
entity_create <- function(entity_data, conn = NULL) {
  # Required fields
  required_fields <- c(
    "hgnc_id",
    "hpo_mode_of_inheritance_term",
    "disease_ontology_id_version",
    "ndd_phenotype",
    "entry_user_id"
  )

  # Convert to list if tibble/data.frame
  if (is.data.frame(entity_data)) {
    entity_data <- as.list(entity_data[1, ])
  }

  # Validate required fields
  missing_fields <- setdiff(required_fields, names(entity_data))

  if (length(missing_fields) > 0) {
    rlang::abort(
      message = paste("Missing required fields:", paste(missing_fields, collapse = ", ")),
      class = c("entity_validation_error", "validation_error"),
      missing_fields = missing_fields
    )
  }

  # Build SQL based on whether is_active is specified
  if (!is.null(entity_data$is_active)) {
    # nolint start: line_length_linter
    sql <- "INSERT INTO ndd_entity (hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version, ndd_phenotype, entry_user_id, is_active) VALUES (?, ?, ?, ?, ?, ?)"
    # nolint end

    params <- list(
      entity_data$hgnc_id,
      entity_data$hpo_mode_of_inheritance_term,
      entity_data$disease_ontology_id_version,
      entity_data$ndd_phenotype,
      entity_data$entry_user_id,
      as.integer(entity_data$is_active)
    )
  } else {
    # Insert entity (is_active defaults to 1 in database)
    # nolint start: line_length_linter
    sql <- "INSERT INTO ndd_entity (hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version, ndd_phenotype, entry_user_id) VALUES (?, ?, ?, ?, ?)"
    # nolint end

    params <- list(
      entity_data$hgnc_id,
      entity_data$hpo_mode_of_inheritance_term,
      entity_data$disease_ontology_id_version,
      entity_data$ndd_phenotype,
      entity_data$entry_user_id
    )
  }

  db_execute_statement(sql, params, conn = conn)

  # Get last insert ID
  result <- db_execute_query("SELECT LAST_INSERT_ID() as entity_id", conn = conn)

  return(as.integer(result$entity_id[1]))
}

#' Deactivate entity
#'
#' Sets is_active = 0 and optionally sets replaced_by field.
#'
#' @param entity_id Integer entity ID to deactivate
#' @param replacement_id Integer ID of replacement entity, or NULL
#'
#' @return Integer count of affected rows (should be 1)
#'
#' @examples
#' \dontrun{
#' # Deactivate without replacement
#' entity_deactivate(5)
#'
#' # Deactivate with replacement
#' entity_deactivate(5, replacement_id = 10)
#' }
#'
#' @export
entity_deactivate <- function(entity_id, replacement_id = NULL) {
  sql <- "UPDATE ndd_entity SET is_active = 0, replaced_by = ? WHERE entity_id = ?"

  params <- list(replacement_id, entity_id)

  db_execute_statement(sql, params)
}

#' Reactivate entity (undo entity_deactivate)
#'
#' Sets is_active = 1 and clears replaced_by. The `is_active = 0` guard makes
#' a concurrent second reactivation a no-op (returns 0 rows).
#'
#' @param entity_id Integer entity ID to reactivate
#' @return Integer count of affected rows (1 on success)
#' @export
entity_reactivate <- function(entity_id) {
  sql <- "UPDATE ndd_entity SET is_active = 1, replaced_by = NULL WHERE entity_id = ? AND is_active = 0"

  db_execute_statement(sql, list(entity_id))
}
