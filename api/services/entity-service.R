# Entity Service Layer for SysNDD API
# Provides business logic for entity CRUD operations
#
# Functions accept pool as parameter (dependency injection)
# Uses entity-repository.R for database operations
# Uses core/errors.R helpers for RFC 9457 errors

#' Require an entity write body at the trust boundary
#'
#' The entity write endpoints (create/rename/deactivate/reactivate) all take
#' `{ <key>: { entity: {...}, ... } }` whose members (entity, review, status)
#' are all objects. An empty body or a non-object member crashed deep in the
#' services with a 500; reject it here with a 400 problem+json instead.
#'
#' @param body The parsed `req$argsBody[[key]]` value.
#' @param key Body key name, used in the error message.
#' @return `body`, unchanged, when it has an `entity` object.
svc_entity_require_body <- function(body, key) {
  if (!is.list(body) || !is.list(body$entity) || !all(vapply(body, is.list, logical(1)))) {
    stop_for_bad_request(paste0(
      "Request body must be a JSON object with an object ", key, ".entity; its other members must be objects too."
    ))
  }
  body
}

#' Validate entity data
#'
#' Validates that all required fields are present and non-empty.
#' Throws bad_request error if validation fails.
#'
#' @param entity_data List with entity fields
#' @return TRUE if valid
#' @examples
#' \dontrun{
#' svc_entity_validate(list(hgnc_id = 123, hpo_mode_of_inheritance_term = "HP:0000006", ...))
#' }
svc_entity_validate <- function(entity_data) {
  required_fields <- c(
    "hgnc_id",
    "hpo_mode_of_inheritance_term",
    "disease_ontology_id_version",
    "ndd_phenotype"
  )

  # Convert to list if tibble/data.frame
  if (is.data.frame(entity_data)) {
    entity_data <- as.list(entity_data[1, ])
  }

  # Check for missing fields
  missing_fields <- setdiff(required_fields, names(entity_data))
  if (length(missing_fields) > 0) {
    stop_for_bad_request(
      paste("Missing required fields:", paste(missing_fields, collapse = ", "))
    )
  }

  # Check for empty values
  for (field in required_fields) {
    value <- entity_data[[field]]
    if (is.null(value) || is.na(value) || (is.character(value) && nchar(trimws(value)) == 0)) {
      stop_for_bad_request(paste("Field", field, "cannot be empty"))
    }
  }

  TRUE
}


#' Check for duplicate entity
#'
#' Checks if an entity with the same quadruple (hgnc_id,
#' hpo_mode_of_inheritance_term, disease_ontology_id_version, ndd_phenotype)
#' exists. Inactive entities count: the unique key `entity_quadruple` covers
#' them too, so the insert would fail on them.
#'
#' @param entity_data List with entity fields
#' @param pool Database connection pool
#' @return Tibble with existing entity or NULL if no duplicate
#' @examples
#' \dontrun{
#' duplicate <- svc_entity_check_duplicate(entity_data, pool)
#' }
svc_entity_check_duplicate <- function(entity_data, pool) {
  existing <- pool %>%
    dplyr::tbl("ndd_entity") %>%
    dplyr::filter(
      hgnc_id == !!entity_data$hgnc_id,
      hpo_mode_of_inheritance_term == !!entity_data$hpo_mode_of_inheritance_term,
      disease_ontology_id_version == !!entity_data$disease_ontology_id_version,
      ndd_phenotype == !!entity_data$ndd_phenotype
    ) %>%
    dplyr::collect()

  if (nrow(existing) > 0) {
    return(existing[1, ])
  }

  NULL
}


#' 409 response naming the entity that already holds a quadruple
#'
#' @param duplicate Single-row tibble from svc_entity_check_duplicate().
#' @return list(status, message, entry)
svc_entity_duplicate_response <- function(duplicate) {
  existing <- paste0("sysndd:", duplicate$entity_id[[1L]])
  # is_active is nullable; only an explicit 0 can be reactivated.
  inactive <- isTRUE(as.integer(duplicate$is_active[[1L]]) == 0L)
  message <- if (inactive) {
    paste0(
      "Conflict. The deactivated entity ", existing, " already covers this gene, inheritance, ",
      "disease and NDD phenotype. Ask an Administrator to reactivate it instead."
    )
  } else {
    paste0("Conflict. Entity ", existing, " with same quadruple already exists.")
  }
  list(status = 409, message = message, entry = duplicate)
}


#' Did a write fail because another request just took the same quadruple?
#'
#' The duplicate check runs before the transaction, so two requests can both
#' pass it. The unique key stops the second one; this turns that into the same
#' 409 the check would have returned.
#'
#' @param error The condition raised by the transaction.
#' @inheritParams svc_entity_check_duplicate
#' @return list(status, message, entry) or NULL when it failed for another reason.
svc_entity_duplicate_race <- function(error, entity_data, pool) {
  if (!grepl("entity_quadruple", conditionMessage(error), fixed = TRUE)) {
    return(NULL)
  }
  duplicate <- svc_entity_check_duplicate(entity_data, pool)
  if (is.null(duplicate)) NULL else svc_entity_duplicate_response(duplicate)
}


# ---------------------------------------------------------------------------
# svc_entity_create_full and svc_entity_rename_full live in
# services/entity-creation-service.R and services/entity-rename-service.R.
# Both depend on the validation and duplicate helpers defined above and must be
# sourced after this file (see api/bootstrap/load_modules.R).
# ---------------------------------------------------------------------------

# ---------------------------------------------------------------------------
# Migrated from legacy-wrappers.R (Phase D, D4)
# ---------------------------------------------------------------------------

#' Deactivate entity (migrated from legacy-wrappers.R)
#'
#' @param entity_id Integer entity ID to deactivate
#' @param replacement_id Integer replacement entity ID (or NULL)
#' @return List with status and message
put_db_entity_deactivation <- function(entity_id, replacement_id = NULL) {
  logger::log_debug("put_db_entity_deactivation: Deactivating entity {entity_id}")

  tryCatch(
    {
      entity_deactivate(entity_id, replacement_id)
      logger::log_info("put_db_entity_deactivation: Deactivated entity {entity_id}")
      return(list(status = 200, message = "OK. Entity deactivated."))
    },
    error = function(e) {
      logger::log_error("put_db_entity_deactivation: Error: {e$message}")
      return(list(status = 500, message = "Error deactivating entity.", error = e$message))
    }
  )
}
