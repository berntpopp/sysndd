# Re-Review Service Layer for SysNDD API
# Provides business logic for dynamic batch management
#
# Functions accept pool as parameter (dependency injection)
# Handles batch creation, assignment, reassignment, and lifecycle.
#
# Selection logic (submit-field allowlist, WHERE/param builders, gene-atomic
# matching, preview, and manual-pick available-entity listing) lives in
# re-review-selection-service.R (#346), sourced BEFORE this file — batch_create()
# and batch_recalculate() below call its select_matching_entities().

#' Create a new re-review batch
#'
#' Creates a new batch with entities matching the provided criteria.
#' Optionally assigns the batch to a user during creation.
#'
#' @param criteria List with batch criteria (at least one required)
#' @param assigned_user_id Optional user_id to assign batch to (can be NULL)
#' @param batch_name Optional custom batch name (auto-generated if NULL)
#' @param pool Database connection pool
#' @return List with status, message, and entry (batch_id, entity_count)
#'
#' @details
#' The batch, its entities, its name and the assignment are written in one
#' transaction. When no entity matches, nothing is written and the status is 400.
#' It is 409 when other batches were created at the same moment.
#'
#' Entity overlap prevention: Excludes entities already in active batches
#' (where re_review_approved = 0 and batch has an assignment).
#'
#' @examples
#' \dontrun{
#' result <- batch_create(
#'   list(date_range = list(start = "2020-01-01", end = "2022-12-31")),
#'   assigned_user_id = 5,
#'   batch_name = "Old entries batch",
#'   pool
#' )
#' }
#'
#' @export
batch_create <- function(criteria, assigned_user_id = NULL, batch_name = NULL, pool) {
  # Validate at least one criterion provided
  has_criteria <- (!is.null(criteria$entity_ids) && length(criteria$entity_ids) > 0) ||
    !is.null(criteria$date_range) ||
    (!is.null(criteria$gene_list) && length(criteria$gene_list) > 0) ||
    !is.null(criteria$status_filter) ||
    !is.null(criteria$disease_id)

  if (!has_criteria) {
    logger::log_warn("Batch creation failed: no criteria provided")
    return(list(
      status = 400,
      message = "At least one selection criterion is required"
    ))
  }

  # Get batch_size from criteria or use default
  batch_size <- if (!is.null(criteria$batch_size)) criteria$batch_size else 20

  result <- re_review_batch_transaction(function(txn_conn) {
    # Gene-atomic selection (fixes issue #29)
    selection <- select_matching_entities(criteria, batch_size = batch_size, conn = txn_conn)
    if (nrow(selection$entities) == 0) {
      return(list(status = 400, message = "No entities match the specified criteria"))
    }
    batch_id <- re_review_batch_insert(selection$entities, batch_name, assigned_user_id, txn_conn)
    list(status = 200, entry = list(
      batch_id = batch_id, entity_count = nrow(selection$entities)
    ))
  }, pool = pool)

  if (result$status != 200) {
    logger::log_warn("Batch creation refused: {result$message}")
    return(result)
  }
  result <- result$entry

  logger::log_info("Batch created",
    batch_id = result$batch_id,
    entity_count = result$entity_count,
    assigned_to = assigned_user_id,
    batch_name = batch_name
  )

  list(
    status = 200,
    message = "Batch created successfully",
    entry = result
  )
}


#' Reassign a batch to a different user
#'
#' Changes the user assignment for an existing batch, or assigns an unassigned
#' one. An archived batch is refused with 409.
#'
#' @param batch_id Integer batch ID to reassign
#' @param new_user_id Integer new user ID to assign batch to
#' @param pool Database connection pool
#' @return List with status and message
#'
#' @examples
#' \dontrun{
#' result <- batch_reassign(batch_id = 15, new_user_id = 8, pool)
#' }
#'
#' @export
batch_reassign <- function(batch_id, new_user_id, pool) {
  state <- re_review_batch_state(batch_id, conn = pool)
  if (state$entity_count == 0) {
    logger::log_warn("Batch reassignment failed: batch not found", batch_id = batch_id)
    return(list(status = 404, message = "Batch not found"))
  }
  if (state$archived) {
    return(list(status = 409, message = "This batch is archived and cannot be assigned."))
  }

  # Check if assignment exists
  existing_assignment <- db_execute_query(
    "SELECT assignment_id, user_id FROM re_review_assignment WHERE re_review_batch = ?",
    list(batch_id),
    conn = pool
  )

  if (nrow(existing_assignment) == 0) {
    # No existing assignment, create one
    db_execute_statement(
      "INSERT INTO re_review_assignment (user_id, re_review_batch) VALUES (?, ?)",
      list(new_user_id, batch_id),
      conn = pool
    )
    logger::log_info("Batch assigned (was unassigned)",
      batch_id = batch_id,
      new_user_id = new_user_id
    )
  } else {
    # Update existing assignment
    old_user_id <- existing_assignment$user_id[1]
    db_execute_statement(
      "UPDATE re_review_assignment SET user_id = ? WHERE re_review_batch = ?",
      list(new_user_id, batch_id),
      conn = pool
    )
    logger::log_info("Batch reassigned",
      batch_id = batch_id,
      old_user_id = old_user_id,
      new_user_id = new_user_id
    )
  }

  list(
    status = 200,
    message = "Batch reassigned successfully"
  )
}


#' Archive a batch (soft delete)
#'
#' Removes the batch's assignment and marks the batch as archived, so it is never
#' assigned or recalculated again. The re_review_entity_connect records are
#' preserved for audit trail; their entities can join a new batch.
#'
#' @param batch_id Integer batch ID to archive
#' @param user_id Integer ID of the user who archives it
#' @param pool Database connection pool
#' @return List with status and message
#'
#' @examples
#' \dontrun{
#' result <- batch_archive(batch_id = 15, user_id = 3, pool)
#' }
#'
#' @export
batch_archive <- function(batch_id, user_id, pool) {
  if (re_review_batch_state(batch_id, conn = pool)$entity_count == 0) {
    logger::log_warn("Batch archive failed: batch not found", batch_id = batch_id)
    return(list(status = 404, message = "Batch not found"))
  }

  db_with_transaction(function(txn_conn) {
    re_review_batch_mark_archived(batch_id, user_id, txn_conn)
  }, pool_obj = pool)

  logger::log_info("Batch archived", batch_id = batch_id, archived_by = user_id)

  list(status = 200, message = "Batch archived successfully")
}


#' Assign specific entities to a user
#'
#' Creates a new batch containing only the specified entities and assigns
#' it to a user. This enables gene-specific assignment workflows.
#'
#' @param entity_ids Vector of entity_id integers to include in batch
#' @param user_id Integer user ID to assign batch to (required)
#' @param batch_name Optional custom batch name (auto-generated if NULL)
#' @param pool Database connection pool
#' @return List with status, message, and entry (batch_id, entity_count)
#'
#' @details
#' Runs in one transaction and writes nothing unless:
#' - entity_ids is not empty (400)
#' - all entity_ids exist and are active (400)
#' - none of the entities is already in an active batch (409)
#' A repeated entity_id counts once.
#'
#' @examples
#' \dontrun{
#' result <- entity_assign(
#'   entity_ids = c(100, 105, 110),
#'   user_id = 5,
#'   batch_name = "Priority genes batch",
#'   pool
#' )
#' }
#'
#' @export
entity_assign <- function(entity_ids, user_id, batch_name = NULL, pool) {
  # Validate entity_ids not empty
  if (is.null(entity_ids) || length(entity_ids) == 0) {
    logger::log_warn("Entity assignment failed: no entities provided")
    return(list(
      status = 400,
      message = "At least one entity_id is required"
    ))
  }

  # Validate user_id provided
  if (is.null(user_id)) {
    logger::log_warn("Entity assignment failed: no user_id provided")
    return(list(
      status = 400,
      message = "user_id is required"
    ))
  }

  entity_ids <- unique(entity_ids)
  if (anyNA(entity_ids)) {
    return(list(status = 400, message = "entity_ids must be integers"))
  }

  result <- re_review_batch_transaction(function(txn_conn) {
    # Two Curators assigning the same entity: the second waits here and then
    # sees the first one's batch in the check below.
    curation_lock_entities(entity_ids, txn_conn)

    placeholders <- paste(rep("?", length(entity_ids)), collapse = ", ")
    entities <- db_execute_query(
      paste0(
        "SELECT e.entity_id, MAX(s.status_id) AS status_id, MAX(r.review_id) AS review_id
         FROM ndd_entity_view e
         LEFT JOIN ndd_entity_review r ON e.entity_id = r.entity_id AND r.is_primary = 1
         LEFT JOIN ndd_entity_status s ON e.entity_id = s.entity_id AND s.is_active = 1
         WHERE e.entity_id IN (", placeholders, ")
         GROUP BY e.entity_id"
      ),
      as.list(entity_ids),
      conn = txn_conn
    )
    missing <- setdiff(entity_ids, entities$entity_id)
    if (length(missing) > 0) {
      return(list(status = 400, message = paste(
        "These entities do not exist or are inactive:", paste(missing, collapse = ", ")
      )))
    }

    in_active_batch <- db_execute_query(
      paste0(
        "SELECT DISTINCT rec.entity_id FROM re_review_entity_connect rec
         INNER JOIN re_review_assignment ra ON rec.re_review_batch = ra.re_review_batch
         WHERE rec.entity_id IN (", placeholders, ")
           AND rec.re_review_approved = 0"
      ),
      as.list(entity_ids),
      conn = txn_conn
    )
    if (nrow(in_active_batch) > 0) {
      return(list(status = 409, message = paste(
        "These entities are already in active batches:",
        paste(in_active_batch$entity_id, collapse = ", ")
      )))
    }

    batch_id <- re_review_batch_insert(entities, batch_name, user_id, txn_conn)
    list(status = 200, entry = list(batch_id = batch_id, entity_count = nrow(entities)))
  }, pool = pool)

  if (result$status != 200) {
    logger::log_warn("Entity assignment refused: {result$message}")
    return(result)
  }
  result <- result$entry

  logger::log_info("Entities assigned to user",
    batch_id = result$batch_id,
    entity_count = result$entity_count,
    user_id = user_id,
    batch_name = batch_name
  )

  list(
    status = 200,
    message = "Entities assigned successfully",
    entry = result
  )
}


#' Recalculate batch entities based on updated criteria
#'
#' Re-calculates which entities belong in a batch based on new criteria.
#' Only allowed for batches nobody has worked on: an assigned, archived or
#' started batch is refused with 409, because recalculating deletes its rows.
#'
#' @param batch_id Integer batch ID to recalculate
#' @param criteria List with new batch criteria
#' @param pool Database connection pool
#' @return List with status, message, and entry (batch_id, entity_count)
#'
#' @details
#' Runs in one transaction. When no entity matches the new criteria the batch
#' keeps its entities and the status is 400.
#'
#' @examples
#' \dontrun{
#' result <- batch_recalculate(
#'   batch_id = 15,
#'   criteria = list(date_range = list(start = "2019-01-01", end = "2021-12-31")),
#'   pool
#' )
#' }
#'
#' @export
batch_recalculate <- function(batch_id, criteria, pool) {
  # Validate at least one criterion provided
  has_criteria <- !is.null(criteria$date_range) ||
    (!is.null(criteria$gene_list) && length(criteria$gene_list) > 0) ||
    !is.null(criteria$status_filter) ||
    !is.null(criteria$disease_id)

  if (!has_criteria) {
    logger::log_warn("Batch recalculation failed: no criteria provided")
    return(list(
      status = 400,
      message = "At least one selection criterion is required"
    ))
  }

  # Get batch_size from criteria or use default
  batch_size <- if (!is.null(criteria$batch_size)) criteria$batch_size else 20

  result <- db_with_transaction(function(txn_conn) {
    state <- re_review_batch_state(batch_id, conn = txn_conn, for_update = TRUE)
    if (state$entity_count == 0) {
      return(list(status = 404, message = "Batch not found"))
    }
    refusal <- if (state$archived) {
      "This batch is archived and cannot be recalculated."
    } else if (state$assigned) {
      "Cannot recalculate assigned batch. Only unassigned batches can be recalculated."
    } else if (state$started) {
      "Cannot recalculate a batch that has already been worked on."
    }
    if (!is.null(refusal)) {
      return(list(status = 409, message = refusal))
    }

    # Gene-atomic selection (fixes issue #29)
    selection <- select_matching_entities(criteria, batch_size = batch_size, conn = txn_conn)
    if (nrow(selection$entities) == 0) {
      return(list(status = 400, message = "No entities match the specified criteria"))
    }

    db_execute_statement(
      "DELETE FROM re_review_entity_connect WHERE re_review_batch = ?",
      list(batch_id),
      conn = txn_conn
    )
    re_review_batch_insert_entities(batch_id, selection$entities, txn_conn)
    list(
      status = 200, batch_id = batch_id,
      entity_count = nrow(selection$entities), old_count = state$entity_count
    )
  }, pool_obj = pool)

  if (result$status != 200) {
    logger::log_warn("Batch recalculation refused: {result$message}", batch_id = batch_id)
    return(result)
  }

  logger::log_info("Batch recalculated",
    batch_id = result$batch_id,
    old_entity_count = result$old_count,
    new_entity_count = result$entity_count
  )

  list(
    status = 200,
    message = "Batch recalculated successfully",
    entry = list(batch_id = result$batch_id, entity_count = result$entity_count)
  )
}
