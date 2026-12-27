# Entity Creation Service Layer for SysNDD API
# Atomic entity+review+status creation orchestration, split out of
# entity-service.R (#346) to keep files under the 600-line ceiling.
# Uses the *-repository.R DB layers plus svc_entity_validate /
# svc_entity_check_duplicate from entity-service.R for shared validation.

#' Create entity with all related data atomically
#'
#' Creates entity, review, publications, phenotypes, variation ontology,
#' and status in a single database transaction. If any step fails, all
#' changes are rolled back - no orphaned records.
#'
#' Validation and external API calls (publication lookups) happen BEFORE
#' the transaction to keep transactions short.
#'
#' @param entity_data List with entity fields
#' @param review_data List with synopsis and review_user_id
#' @param status_data List with category_id, problematic, status_user_id
#' @param publications Tibble with publication_id and publication_type (or NULL)
#' @param phenotypes Tibble with phenotype_id and modifier_id (or NULL)
#' @param variation_ontology Tibble with vario_id and modifier_id (or NULL)
#' @param direct_approval Logical - if TRUE, approve review and status in same transaction
#' @param approving_user_id Integer user ID for approval (required if direct_approval = TRUE)
#' @param pool Database connection pool
#' @return List with status, message, and entry
#'
#' @examples
#' \dontrun{
#' result <- svc_entity_create_full(
#'   entity_data = list(hgnc_id = 123, ...),
#'   review_data = list(synopsis = "...", review_user_id = 10),
#'   status_data = list(category_id = 1, problematic = 0),
#'   publications = tibble(publication_id = c("PMID:123"), publication_type = c("additional_references")),
#'   phenotypes = tibble(phenotype_id = c("HP:0001249"), modifier_id = c("1")),
#'   variation_ontology = NULL,
#'   direct_approval = FALSE,
#'   approving_user_id = NULL,
#'   pool = pool
#' )
#' }
# nolint start: cyclocomp_linter
svc_entity_create_full <- function(entity_data, review_data, status_data,
                                   publications = NULL, phenotypes = NULL,
                                   variation_ontology = NULL,
                                   direct_approval = FALSE,
                                   approving_user_id = NULL,
                                   pool) {
  logger::log_info(
    "Starting full entity creation",
    hgnc_id = entity_data$hgnc_id,
    direct_approval = direct_approval
  )

  # --- Phase 1: Validation (before transaction, uses pool) ---

  # Validate entity fields
  svc_entity_validate(entity_data)

  # Check for duplicate entity

  duplicate <- svc_entity_check_duplicate(entity_data, pool)
  if (!is.null(duplicate)) {
    logger::log_warn(
      "Duplicate entity detected",
      hgnc_id = entity_data$hgnc_id,
      existing_entity_id = duplicate$entity_id
    )
    return(svc_entity_duplicate_response(duplicate))
  }

  # Validate publication IDs exist in publication table (if publications provided)
  if (!is.null(publications) && nrow(publications) > 0) {
    tryCatch(
      publication_validate_ids(publications$publication_id),
      publication_validation_error = function(e) {
        logger::log_error(
          "Publication validation failed before transaction",
          error = e$message
        )
        rlang::abort(
          message = e$message,
          class = "entity_creation_validation_error"
        )
      }
    )
  }

  # --- Phase 2: All DB writes in a single transaction ---

  tryCatch(
    {
      result <- db_with_transaction(function(txn_conn) {
        # Step 1: Create entity
        entity_id <- entity_create(entity_data, conn = txn_conn)
        logger::log_debug("Transaction: entity created", entity_id = entity_id)

        # Step 2: Create review (add entity_id to review_data)
        review_data$entity_id <- entity_id
        review_id <- review_create(review_data, conn = txn_conn)
        logger::log_debug("Transaction: review created", review_id = review_id)

        # Step 3: Connect publications to review
        if (!is.null(publications) && nrow(publications) > 0) {
          publication_connect_to_review(
            review_id, entity_id, publications,
            conn = txn_conn
          )
          logger::log_debug(
            "Transaction: {nrow(publications)} publications connected"
          )
        }

        # Step 4: Connect phenotypes to review
        if (!is.null(phenotypes) && nrow(phenotypes) > 0) {
          phenotype_connect_to_review(
            review_id, entity_id, phenotypes,
            conn = txn_conn
          )
          logger::log_debug(
            "Transaction: {nrow(phenotypes)} phenotypes connected"
          )
        }

        # Step 5: Connect variation ontology to review
        if (!is.null(variation_ontology) && nrow(variation_ontology) > 0) {
          variation_ontology_connect_to_review(
            review_id, entity_id, variation_ontology,
            conn = txn_conn
          )
          logger::log_debug(
            "Transaction: {nrow(variation_ontology)} variation ontology terms connected"
          )
        }

        # Step 6: Create status
        status_data$entity_id <- entity_id
        status_id <- status_create(status_data, conn = txn_conn)
        logger::log_debug("Transaction: status created", status_id = status_id)

        # Step 7: Direct approval (if requested)
        if (direct_approval && !is.null(approving_user_id)) {
          # Approve review: set is_primary, review_approved, approving_user_id
          db_execute_statement(
            "UPDATE ndd_entity_review SET is_primary = 1, review_approved = 1, approving_user_id = ? WHERE review_id = ?", # nolint: line_length_linter
            list(approving_user_id, review_id),
            conn = txn_conn
          )
          logger::log_debug(
            "Transaction: review approved",
            review_id = review_id
          )

          # Approve status: set is_active, status_approved, approving_user_id
          db_execute_statement(
            "UPDATE ndd_entity_status SET is_active = 1, status_approved = 1, approving_user_id = ? WHERE status_id = ?", # nolint: line_length_linter
            list(approving_user_id, status_id),
            conn = txn_conn
          )
          logger::log_debug(
            "Transaction: status approved",
            status_id = status_id
          )
        }

        # Return all IDs from transaction
        list(
          entity_id = entity_id,
          review_id = review_id,
          status_id = status_id
        )
      }, pool_obj = pool)

      logger::log_info(
        "Full entity creation completed atomically",
        entity_id = result$entity_id,
        review_id = result$review_id,
        status_id = result$status_id,
        direct_approval = direct_approval
      )

      return(list(
        status = 200,
        message = "OK. Entry created.",
        entry = tibble::tibble(
          entity_id = result$entity_id,
          review_id = result$review_id,
          status_id = result$status_id
        )
      ))
    },
    entity_creation_validation_error = function(e) {
      logger::log_error("Entity creation validation failed", error = e$message)
      return(list(
        status = 400,
        message = paste("Bad Request.", e$message),
        error = e$message
      ))
    },
    db_transaction_error = function(e) {
      race <- svc_entity_duplicate_race(e, entity_data, pool)
      if (!is.null(race)) {
        return(race)
      }
      logger::log_error(
        "Entity creation transaction failed - all changes rolled back",
        error = e$message,
        hgnc_id = entity_data$hgnc_id
      )
      return(list(
        status = 500,
        message = "Internal Server Error. Entity creation failed. All changes rolled back.",
        error = e$message
      ))
    },
    error = function(e) {
      logger::log_error(
        "Unexpected error during entity creation",
        error = e$message,
        hgnc_id = entity_data$hgnc_id
      )
      return(list(
        status = 500,
        message = "Internal Server Error. Entity creation failed.",
        error = e$message
      ))
    }
  )
}
# nolint end
