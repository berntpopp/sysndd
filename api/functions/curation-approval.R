# functions/curation-approval.R
#
# The one implementation of "make this review/status row the live one".
#
# Reviews and statuses follow the same rules on two tables: at most one row per
# entity is live (is_primary / is_active) and approved, approving a row demotes
# its predecessor and dismisses the entity's other pending rows, and dismissing
# a row only records who decided. review_approve() and status_approve() are the
# public entry points; both delegate here.
#
# STATEMENT ORDER IS PART OF THE CONTRACT. The database refuses a second row
# with (live AND approved) for one entity, and it checks after every statement,
# not at commit. So the predecessor is demoted first and the new row is promoted
# in a single UPDATE.
#
# LOCK ORDER. Every curation write takes the parent `ndd_entity` row first
# (curation_lock_entities()), then review/status rows, then re-review rows, then
# provenance assertions. Keep that order: the reverse can deadlock a save
# against an approval.

#' Table and column names for one kind of approvable row
#'
#' @param kind "review" or "status".
#' @return Named list(table, id, live, approved).
#' @keywords internal
curation_row_spec <- function(kind) {
  switch(kind,
    review = list(
      kind = "review", table = "ndd_entity_review", id = "review_id",
      live = "is_primary", approved = "review_approved"
    ),
    status = list(
      kind = "status", table = "ndd_entity_status", id = "status_id",
      live = "is_active", approved = "status_approved"
    ),
    stop("kind must be 'review' or 'status'")
  )
}

.curation_placeholders <- function(values) {
  paste(rep("?", length(values)), collapse = ", ")
}

#' Serialize curation writes on one or more entities
#'
#' Locks the parent `ndd_entity` rows until the surrounding transaction ends.
#' It must be the FIRST statement of that transaction: InnoDB takes its
#' REPEATABLE READ snapshot at the first plain SELECT, so a read before this
#' lock would hide what the previous lock holder committed.
#'
#' @param entity_ids Integer vector of entity ids.
#' @param conn The open transaction connection.
#' @return invisible(NULL)
#' @export
curation_lock_entities <- function(entity_ids, conn) {
  entity_ids <- sort(unique(as.integer(entity_ids)))
  if (length(entity_ids) > 0L) {
    db_execute_query(
      paste0(
        "SELECT entity_id FROM ndd_entity WHERE entity_id IN (",
        .curation_placeholders(entity_ids), ") ORDER BY entity_id FOR UPDATE"
      ),
      as.list(entity_ids),
      conn = conn
    )
  }
  invisible(NULL)
}

#' Look up which entity owns each review or status row
#'
#' An unknown or malformed id is a client error, never a silent no-op.
#'
#' @inheritParams curation_row_spec
#' @param ids Integer vector of review or status ids.
#' @param conn Pool or connection. Outside a transaction, pass the pool so this
#'   read does not fix the transaction's snapshot (see curation_lock_entities()).
#' @return Tibble(id, entity_id), one row per distinct id.
#' @export
curation_rows_owner <- function(kind, ids, conn = NULL) {
  spec <- curation_row_spec(kind)
  ids <- unique(suppressWarnings(as.integer(ids)))
  if (length(ids) == 0L || anyNA(ids)) {
    stop_for_bad_request(paste0(spec$id, " must be an integer."))
  }

  rows <- db_execute_query(
    paste0(
      "SELECT ", spec$id, " AS id, entity_id FROM ", spec$table,
      " WHERE ", spec$id, " IN (", .curation_placeholders(ids), ")"
    ),
    as.list(ids),
    conn = conn
  )
  unknown <- setdiff(ids, as.integer(rows$id))
  if (length(unknown) > 0L) {
    stop_for_not_found(paste0("Unknown ", spec$id, ": ", paste(unknown, collapse = ", "), "."))
  }
  tibble::tibble(id = as.integer(rows$id), entity_id = as.integer(rows$entity_id))
}

#' Pending rows, i.e. drafts no Curator has decided on yet
#'
#' @inheritParams curation_row_spec
#' @param entity_ids Optional integer vector limiting the read.
#' @param conn Pool or connection.
#' @return Tibble(id, entity_id) ordered by entity, newest row first.
#' @export
curation_pending_rows <- function(kind, entity_ids = NULL, conn = NULL) {
  spec <- curation_row_spec(kind)
  sql <- paste0(
    "SELECT ", spec$id, " AS id, entity_id FROM ", spec$table,
    " WHERE ", spec$approved, " = 0 AND approving_user_id IS NULL"
  )
  params <- list()
  if (!is.null(entity_ids)) {
    entity_ids <- unique(as.integer(entity_ids))
    if (length(entity_ids) == 0L) {
      return(tibble::tibble(id = integer(), entity_id = integer()))
    }
    sql <- paste0(sql, " AND entity_id IN (", .curation_placeholders(entity_ids), ")")
    params <- as.list(entity_ids)
  }
  rows <- db_execute_query(
    paste0(sql, " ORDER BY entity_id, ", spec$id, " DESC"), params, conn = conn
  )
  tibble::tibble(id = as.integer(rows$id), entity_id = as.integer(rows$entity_id))
}

#' The live row of each entity and the newest row still in play
#'
#' Used by the approval queues to flag "the other half of this entity has a
#' change waiting too". A dismissed draft and a superseded approved row are
#' history, so neither can be the newest row.
#'
#' @inheritParams curation_row_spec
#' @param entity_ids Integer vector of entity ids.
#' @param conn Pool or connection.
#' @return For kind "status" a tibble(entity_id, active_status, active_category,
#'   newest_status, newest_category, status_change); for "review" a
#'   tibble(entity_id, active_review, newest_review, review_change). An entity
#'   without a live row reports its newest row as the active one.
#' @export
curation_live_and_newest <- function(kind, entity_ids, conn = NULL) {
  spec <- curation_row_spec(kind)
  category <- if (identical(kind, "status")) "category_id" else "NULL"
  entity_ids <- unique(as.integer(entity_ids))
  rows <- if (length(entity_ids) > 0L) {
    db_execute_query(
      paste0(
        "SELECT entity_id, ", spec$id, " AS id, ", category, " AS category_id, ",
        "COALESCE(", spec$live, ", 0) AS live FROM ", spec$table,
        " WHERE entity_id IN (", .curation_placeholders(entity_ids), ") AND (", spec$live,
        " = 1 OR (", spec$approved, " = 0 AND approving_user_id IS NULL))",
        " ORDER BY entity_id, ", kind, "_date DESC, ", spec$id, " DESC"
      ),
      as.list(entity_ids),
      conn = conn
    )
  } else {
    tibble::tibble(
      entity_id = integer(), id = integer(), category_id = integer(), live = integer()
    )
  }

  newest <- rows[!duplicated(rows$entity_id), , drop = FALSE]
  live <- rows[rows$live == 1, , drop = FALSE]
  active <- live[match(newest$entity_id, live$entity_id), , drop = FALSE]
  active[is.na(active$id), ] <- newest[is.na(active$id), ]

  out <- tibble::tibble(entity_id = newest$entity_id)
  out[[paste0("active_", kind)]] <- active$id
  if (identical(kind, "status")) out$active_category <- active$category_id
  out[[paste0("newest_", kind)]] <- newest$id
  if (identical(kind, "status")) out$newest_category <- newest$category_id
  out[[paste0(kind, "_change")]] <- as.numeric(active$id != newest$id)
  out
}

#' Refuse a decision on rows somebody has already decided on
#'
#' A request from a page loaded a while ago can name a row that is no longer
#' pending. Dismissing the live row would take the entity off the public site,
#' and approving an old row would replace newer curation. A live row is only ever
#' replaced, by approving another one; to use a dismissed draft, save it again.
#'
#' @inheritParams curation_row_spec
#' @param rows Data frame(id, approved, approving_user_id), read under the entity
#'   lock.
#' @return invisible(NULL); raises a 409 otherwise.
#' @keywords internal
.curation_require_pending <- function(kind, rows) {
  approved <- rows$id[rows$approved %in% 1L]
  dismissed <- rows$id[!rows$approved %in% 1L & !is.na(rows$approving_user_id)]
  if (length(approved) > 0L) {
    stop_for_conflict(paste0(
      "The ", kind, " (", paste(approved, collapse = ", "), ") was already approved. ",
      "Nothing was changed. Reload the page to see the current state."
    ))
  }
  if (length(dismissed) > 0L) {
    stop_for_conflict(paste0(
      "The ", kind, " (", paste(dismissed, collapse = ", "), ") was already dismissed, for ",
      "example because another edit of this entity was approved. Nothing was changed. ",
      "To use it anyway, open it, save it again and then approve it."
    ))
  }
  invisible(NULL)
}

#' Approve or dismiss review/status rows on an open transaction
#'
#' @inheritParams curation_row_spec
#' @param rows Tibble(id, entity_id) from curation_rows_owner().
#' @param approving_user_id Integer id of the deciding user.
#' @param approved TRUE approves and makes the rows live; FALSE dismisses them.
#' @param conn The open transaction connection.
#' @return Integer vector of the row ids.
#' @keywords internal
.curation_apply_decision <- function(kind, rows, approving_user_id, approved, conn) {
  spec <- curation_row_spec(kind)
  entities <- unique(rows$entity_id)
  set_rows <- function(assignments, ids, params = list()) {
    if (length(ids) > 0L) {
      db_execute_statement(
        paste0(
          "UPDATE ", spec$table, " SET ", assignments, " WHERE ", spec$id,
          " IN (", .curation_placeholders(ids), ")"
        ),
        c(params, as.list(ids)),
        conn = conn
      )
    }
  }

  curation_lock_entities(entities, conn)

  # Read by entity alone and write by primary key. With more conditions the
  # database may pick an index that locks rows of other entities. FOR UPDATE
  # reads the current rows even when the caller's transaction took its snapshot
  # earlier.
  current <- db_execute_query(
    paste0(
      "SELECT ", spec$id, " AS id, ", spec$live, " AS live, ", spec$approved,
      " AS approved, approving_user_id FROM ", spec$table,
      " WHERE entity_id IN (", .curation_placeholders(entities), ") FOR UPDATE"
    ),
    as.list(entities),
    conn = conn
  )
  .curation_require_pending(kind, current[current$id %in% rows$id, , drop = FALSE])

  lost <- integer()
  if (approved) {
    others <- current[!current$id %in% rows$id, , drop = FALSE]
    lost <- as.integer(others$id[others$approved %in% 0L & is.na(others$approving_user_id)])

    # Demote the predecessor before promoting, see the file header.
    set_rows(paste(spec$live, "= 0"), others$id[others$live %in% 1L])
    set_rows(
      paste0(spec$live, " = 1, ", spec$approved, " = 1, approving_user_id = ?"),
      rows$id, list(approving_user_id)
    )
    # The entity's other pending rows lost against this one: dismiss them.
    set_rows("approving_user_id = ?", lost, list(approving_user_id))
  } else {
    set_rows(
      paste0(spec$approved, " = 0, approving_user_id = ?"), rows$id, list(approving_user_id)
    )
  }

  # A dismissed draft is decided as well. Its submitted re-review is closed with
  # it; left open, it would offer a draft for approval that must not go live.
  sync_args <- list(approving_user_id = approving_user_id, conn = conn, entity_ids = entities)
  sync_args[[paste0(kind, "_ids")]] <- c(rows$id, lost)
  do.call(sync_rereview_approval, sync_args)

  rows$id
}

#' Approve or dismiss review/status rows
#'
#' At most one row per entity can be live, so approving two rows of the same
#' entity in one call is refused instead of letting the last one win. Every row
#' must still be pending, see .curation_require_pending().
#'
#' @inheritParams curation_row_spec
#' @param ids Integer vector of review or status ids.
#' @param approving_user_id Integer id of the deciding user.
#' @param approved TRUE to approve, FALSE to dismiss.
#' @param conn Open transaction connection, or NULL to run in an own transaction.
#' @return Integer vector of the row ids.
#' @export
curation_decide_rows <- function(kind, ids, approving_user_id, approved = TRUE, conn = NULL) {
  spec <- curation_row_spec(kind)
  if (is.null(approving_user_id) || length(approving_user_id) != 1L || is.na(approving_user_id)) {
    stop_for_bad_request("approving_user_id is required.")
  }
  rows <- curation_rows_owner(kind, ids, conn = conn)
  if (isTRUE(approved) && anyDuplicated(rows$entity_id)) {
    stop_for_bad_request(paste0("Approve only one ", spec$kind, " per entity."))
  }

  if (!is.null(conn)) {
    return(.curation_apply_decision(kind, rows, approving_user_id, isTRUE(approved), conn))
  }
  db_with_transaction(function(txn_conn) {
    .curation_apply_decision(kind, rows, approving_user_id, isTRUE(approved), txn_conn)
  })
}
