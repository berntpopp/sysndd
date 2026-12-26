# Approval Service Layer for SysNDD API
# Provides business logic for review and status approval workflows
#
# Functions accept pool as parameter (dependency injection)
# Handles both single ID and "all" batch operations
# The row writes live in functions/curation-approval.R

#' Approve or dismiss reviews (service layer)
#'
#' Business logic for the review approval workflow. Handles a single review_id, a
#' vector of them, or "all" for batch approval of pending reviews.
#'
#' #612 -- APPROVAL IS WHEN THE SERVED SET BECOMES REAL. Write reconciliation
#' gates its rejection edges on `review_write_save_determines_served_set()`, so
#' on the ordinary edit-then-approve-separately workflow a removed term does not
#' have its assertion retired on save. This function therefore reconciles each
#' affected entity after approving, REJECTION-ONLY
#' (`variation_provenance_reconcile_on_approval()`): approving a review is an act
#' on the review, not a per-term reading of machine evidence, so it must never
#' promote anything to `confirmed`.
#'
#' The approval and the reconciliation share ONE transaction scope, so a
#' reconciliation failure rolls the approval back rather than leaving an entity
#' whose served terms and provenance disagree.
#'
#' Direct approval does NOT come through here: `review_write_mutate()`
#' (services/review-write-service.R) calls `review_approve()` itself on its own
#' transaction, having already reconciled in that same transaction. The live
#' callers are `PUT /api/review/approve/<review_id_requested>` and
#' `PUT /api/re_review/approve/<re_review_id>`.
#'
#' @param review_id Review ID(s), or "all". Approving "all" approves the newest
#'   pending review of every entity; dismissing "all" dismisses every pending one.
#' @param user_id User performing the approval
#' @param approve Logical - TRUE to approve, FALSE to dismiss
#' @param pool Database connection pool (or a caller-owned DBI connection)
#' @return List with status, message, entry (the decided review_ids) and, for
#'   "all", `skipped`: the older pending reviews that were dismissed, with the
#'   review that was approved in their place.
#' @examples
#' \dontrun{
#' result <- svc_approval_review_approve(42, user_id = 10, approve = TRUE, pool = pool)
#' result <- svc_approval_review_approve("all", user_id = 10, approve = TRUE, pool = pool)
#' }
svc_approval_review_approve <- function(review_id, user_id, approve = FALSE, pool) {
  svc_approval_decide(
    "review", review_id, user_id, approve, pool,
    after_approval = function(entity_ids, conn) {
      # The served set is read AFTER the approval has run on this connection, so
      # it observes the review this scope just made primary and approved. An
      # empty served set is meaningful, not a reason to skip -- see
      # variation_provenance_reconcile_on_approval().
      for (entity_id in entity_ids) {
        variation_provenance_reconcile_on_approval(
          entity_id = entity_id, review_user_id = user_id, conn = conn
        )
      }
    }
  )
}

#' Approve or dismiss status entries (service layer)
#'
#' @param status_id Status ID(s), or "all", as in svc_approval_review_approve()
#' @param user_id User performing the approval
#' @param approve Logical - TRUE to approve, FALSE to dismiss
#' @param pool Database connection pool (or a caller-owned DBI connection)
#' @return List with status, message, entry (the decided status_ids) and, for
#'   "all", `skipped` as in svc_approval_review_approve()
#' @examples
#' \dontrun{
#' result <- svc_approval_status_approve(42, user_id = 10, approve = TRUE, pool = pool)
#' result <- svc_approval_status_approve("all", user_id = 10, approve = TRUE, pool = pool)
#' }
svc_approval_status_approve <- function(status_id, user_id, approve = FALSE, pool) {
  svc_approval_decide("status", status_id, user_id, approve, pool)
}

#' Shared body of the two approval services
#'
#' @param kind "review" or "status".
#' @param ids Row id(s) or "all".
#' @param after_approval Function(entity_ids, conn) run in the same transaction
#'   after an approval (not after a dismissal).
#' @inheritParams svc_approval_status_approve
#' @keywords internal
svc_approval_decide <- function(kind, ids, user_id, approve, pool,
                                after_approval = function(entity_ids, conn) NULL) {
  if (is.null(ids) || is.null(user_id)) {
    return(list(status = 400, error = "Submitted data can not be null."))
  }
  approve <- as.logical(approve)
  if (length(approve) != 1L || is.na(approve)) {
    return(list(status = 400, error = "The decision must be TRUE or FALSE."))
  }

  label <- if (identical(kind, "review")) "Review" else "Status"
  plural <- if (identical(kind, "review")) "reviews" else "statuses"
  decision <- if (approve) "approved" else "dismissed"

  nothing_to_do <- list(
    status = 200, message = paste0("OK. No pending ", plural, "."), entry = integer(0)
  )
  if (length(ids) == 0L) {
    return(nothing_to_do)
  }

  # Which entities are affected is read before the transaction opens, so its
  # first statement can be the entity lock (see curation_lock_entities()).
  is_all <- length(ids) == 1L && identical(as.character(ids), "all")
  affected <- if (is_all) {
    curation_pending_rows(kind, conn = pool)
  } else {
    curation_rows_owner(kind, ids, conn = pool)
  }
  if (nrow(affected) == 0L) {
    return(nothing_to_do)
  }

  outcome <- db_write_transaction(pool, "approval_decision", fn = function(conn) {
    entity_ids <- sort(unique(affected$entity_id))
    curation_lock_entities(entity_ids, conn)

    skipped <- NULL
    row_ids <- affected$id
    if (is_all) {
      # Read again under the lock: another Curator may have decided meanwhile.
      pending <- curation_pending_rows(kind, entity_ids, conn = conn)
      # Newest first within an entity, so the first row of each wins. Dismissing
      # has no winner: every pending row is dismissed.
      loses <- approve & duplicated(pending$entity_id)
      newest <- pending[!loses, , drop = FALSE]
      older <- pending[loses, , drop = FALSE]
      row_ids <- newest$id
      entity_ids <- newest$entity_id
      skipped <- tibble::tibble(entity_id = older$entity_id)
      skipped[[paste0(kind, "_id")]] <- older$id
      skipped[[paste0("approved_", kind, "_id")]] <-
        newest$id[match(older$entity_id, newest$entity_id)]
    }

    if (length(row_ids) > 0L) {
      curation_decide_rows(kind, row_ids, user_id, approve, conn = conn)
      if (approve) after_approval(entity_ids, conn)
    }
    list(ids = row_ids, skipped = skipped)
  })

  if (length(outcome$ids) == 0L) {
    return(nothing_to_do)
  }

  message <- paste0("OK. ", label, " ", decision, ".")
  if (is_all) {
    message <- paste0("OK. ", length(outcome$ids), " ", plural, " ", decision, ".")
    if (nrow(outcome$skipped) > 0L) {
      message <- paste0(
        message, " Dismissed ", nrow(outcome$skipped), " older pending ", plural,
        " of the same entities."
      )
    }
  }

  result <- list(status = 200, message = message, entry = outcome$ids)
  result$skipped <- outcome$skipped
  result
}
