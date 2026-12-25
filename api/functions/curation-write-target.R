# functions/curation-write-target.R
#
# Decides WHICH row an edit of a review or a status may write to, and who may
# do it. Shared by services/review-write-service.R and
# services/status-write-service.R.
#
# COPY ON WRITE. An approved row is part of the published record (or of its
# history), so an edit never touches it: the edit becomes a new pending row that
# a Curator approves later. A pending row is a draft and is updated in place.
#
# RE-REVIEWS. A batch row (re_review_entity_connect) starts out linked to the
# live review and status. The first save forks the live row and links that one
# batch row to the new draft; every later save updates the same draft, even when
# a stale browser tab still submits the id of the live row.
#
# OWNERSHIP. Curators and Administrators may edit any draft. A Reviewer may edit
# drafts they wrote themselves and rows linked to an open re-review assigned to
# them. They may start a new row only for such a re-review.

#' Does this role have Curator rights?
#'
#' @param user_role Role name from the authenticated request; NULL is treated as
#'   the least privileged role.
#' @return TRUE for Curator and Administrator.
#' @export
curation_is_curator <- function(user_role) {
  isTRUE(user_role %in% c("Curator", "Administrator"))
}

#' Open re-review rows of one entity that sit in an assigned batch
#'
#' @param entity_id Integer entity id.
#' @param conn The open transaction connection.
#' @param re_review_entity_id Optional id limiting the read to one row.
#' @return Tibble of re_review_entity_connect rows plus `assigned_user_id`.
#' @keywords internal
.re_review_open_rows <- function(entity_id, conn, re_review_entity_id = NULL) {
  sql <- paste(
    "SELECT c.re_review_entity_id, c.review_id, c.status_id, a.user_id AS assigned_user_id",
    "FROM re_review_entity_connect c",
    "JOIN re_review_assignment a ON a.re_review_batch = c.re_review_batch",
    "WHERE c.entity_id = ? AND COALESCE(c.re_review_approved, 0) = 0"
  )
  params <- list(as.integer(entity_id))
  if (!is.null(re_review_entity_id)) {
    sql <- paste(sql, "AND c.re_review_entity_id = ?")
    params <- c(params, list(re_review_entity_id))
  }
  db_execute_query(
    paste(sql, "ORDER BY c.re_review_entity_id FOR UPDATE"), params, conn = conn
  )
}

#' Find the one re-review row a save belongs to
#'
#' Only this row is linked to the saved draft and marked as saved. Other batch
#' rows of the same entity (finished, archived or assigned to someone else) keep
#' their links.
#'
#' @inheritParams .re_review_open_rows
#' @inheritParams curation_row_spec
#' @param row_id Review or status id the client submitted, or NULL. It breaks
#'   the tie when the client did not send `re_review_entity_id`. Among rows that
#'   are still equal, the one assigned to the caller wins, then the oldest.
#' @param user_id Integer id of the authenticated user.
#' @param user_role Role of the authenticated user.
#' @return Single-row tibble from .re_review_open_rows().
#' @export
re_review_find_link <- function(kind, entity_id, row_id, user_id, user_role, conn,
                                re_review_entity_id = NULL) {
  if (!is.null(re_review_entity_id)) {
    re_review_entity_id <- suppressWarnings(as.integer(re_review_entity_id))
    if (length(re_review_entity_id) != 1L || is.na(re_review_entity_id)) {
      stop_for_bad_request("re_review_entity_id must be an integer.")
    }
  }
  rows <- .re_review_open_rows(entity_id, conn, re_review_entity_id)

  if (!curation_is_curator(user_role)) {
    rows <- rows[rows$assigned_user_id == user_id, , drop = FALSE]
    if (nrow(rows) == 0L) {
      stop_for_forbidden("This entity has no open re-review assigned to you.")
    }
  } else if (nrow(rows) == 0L) {
    stop_for_not_found("This entity has no open re-review in an assigned batch.")
  }

  if (!is.null(row_id)) {
    linked <- rows[[curation_row_spec(kind)$id]]
    matching <- rows[!is.na(linked) & linked == row_id, , drop = FALSE]
    if (nrow(matching) > 0L) {
      rows <- matching
    }
  }
  own <- rows$assigned_user_id %in% user_id
  if (any(own)) {
    rows <- rows[own, , drop = FALSE]
  }
  rows[1L, , drop = FALSE]
}

#' Lock and read one review or status row
#'
#' @inheritParams curation_row_spec
#' @param row_id Integer review or status id.
#' @param conn The open transaction connection.
#' @return Single-row tibble, or NULL when the id does not exist.
#' @keywords internal
.curation_read_row <- function(kind, row_id, conn) {
  spec <- curation_row_spec(kind)
  row <- db_execute_query(
    paste0("SELECT * FROM ", spec$table, " WHERE ", spec$id, " = ? FOR UPDATE"),
    list(as.integer(row_id)),
    conn = conn
  )
  if (nrow(row) == 1L) row else NULL
}

.curation_row_is_approved <- function(row, spec) {
  isTRUE(as.integer(row[[spec$approved]][[1L]]) == 1L)
}

#' Is this review or status already approved?
#'
#' @inheritParams .curation_read_row
#' @return TRUE when the row exists and is approved, live or superseded.
#' @export
curation_is_approved <- function(kind, row_id, conn) {
  row <- .curation_read_row(kind, row_id, conn)
  !is.null(row) && .curation_row_is_approved(row, curation_row_spec(kind))
}

#' Refuse a Reviewer who starts a new review or status outside their re-reviews
#'
#' The author of a draft may keep editing it, so without this check a Reviewer
#' could put a draft of their own on any entity.
#'
#' @param link Row from re_review_find_link(), or NULL outside a re-review.
#' @param user_role Role of the authenticated user.
#' @return invisible(TRUE); raises a 403 otherwise.
#' @export
curation_require_may_create <- function(link, user_role) {
  if (is.null(link) && !curation_is_curator(user_role)) {
    stop_for_forbidden(
      "Reviewers can only add reviews and statuses to entities assigned to them for re-review."
    )
  }
  invisible(TRUE)
}

#' Decide where an edit goes: update a draft or fork an approved row
#'
#' Must run on the write's transaction, after curation_lock_entities().
#'
#' @inheritParams re_review_find_link
#' @param link Row from re_review_find_link(), or NULL outside a re-review.
#' @return list(action = "update" | "fork", row_id, row), where `row` is the
#'   current content of the draft (update) or of the approved source (fork).
#' @export
curation_resolve_target <- function(kind, entity_id, row_id, link, user_id, user_role, conn) {
  spec <- curation_row_spec(kind)
  user_field <- paste0(spec$kind, "_user_id")

  row <- .curation_read_row(kind, row_id, conn)
  if (is.null(row)) {
    stop_for_not_found(paste0("Unknown ", spec$id, ": ", row_id, "."))
  }
  if (!identical(as.integer(row$entity_id), as.integer(entity_id))) {
    stop_for_bad_request(paste0(spec$id, " does not belong to entity_id."))
  }

  linked_id <- if (is.null(link)) NA_integer_ else as.integer(link[[spec$id]])
  approved <- .curation_row_is_approved(row, spec)

  # A stale tab still submits the live row although this re-review already has a
  # draft. Continue that draft instead of leaving a second one in the queue.
  if (approved && !is.na(linked_id) && linked_id != as.integer(row_id)) {
    draft <- .curation_read_row(kind, linked_id, conn)
    if (!is.null(draft) && identical(as.integer(draft$entity_id), as.integer(entity_id)) &&
        !.curation_row_is_approved(draft, spec)) {
      row <- draft
      row_id <- linked_id
      approved <- FALSE
    }
  }

  if (!curation_is_curator(user_role)) {
    allowed <- if (approved) {
      !is.null(link)
    } else {
      isTRUE(as.integer(row[[user_field]]) == as.integer(user_id)) ||
        isTRUE(linked_id == as.integer(row_id)) ||
        any(.re_review_assigned_ids(kind, entity_id, user_id, conn) == as.integer(row_id))
    }
    if (!allowed) {
      stop_for_forbidden(
        "Reviewers can only edit their own drafts and entities assigned to them for re-review."
      )
    }
  }

  list(
    action = if (approved) "fork" else "update",
    row_id = as.integer(row_id),
    row = row
  )
}

.re_review_assigned_ids <- function(kind, entity_id, user_id, conn) {
  rows <- .re_review_open_rows(entity_id, conn)
  ids <- rows[[curation_row_spec(kind)$id]][rows$assigned_user_id == user_id]
  ids[!is.na(ids)]
}

#' Link one re-review row to the draft that was just saved
#'
#' @inheritParams curation_row_spec
#' @param re_review_entity_id Integer id of the re-review row.
#' @param row_id Integer id of the saved review or status.
#' @param conn The open transaction connection.
#' @return Integer count of affected rows.
#' @export
re_review_link_saved_row <- function(kind, re_review_entity_id, row_id, conn) {
  spec <- curation_row_spec(kind)
  db_execute_statement(
    paste0(
      "UPDATE re_review_entity_connect SET re_review_", spec$kind, "_saved = 1, ",
      spec$id, " = ? WHERE re_review_entity_id = ?"
    ),
    list(as.integer(row_id), as.integer(re_review_entity_id)),
    conn = conn
  )
}

#' Refuse a Reviewer who acts on a re-review that is not assigned to them
#'
#' @param re_review_entity_id Integer id of the re-review row.
#' @param user_id Integer id of the authenticated user.
#' @param user_role Role of the authenticated user.
#' @param conn Pool or connection.
#' @return invisible(TRUE); raises a 400, 403 or 404 otherwise.
#' @export
re_review_require_access <- function(re_review_entity_id, user_id, user_role, conn = NULL) {
  re_review_entity_id <- suppressWarnings(as.integer(re_review_entity_id))
  if (length(re_review_entity_id) != 1L || is.na(re_review_entity_id)) {
    stop_for_bad_request("re_review_entity_id must be an integer.")
  }
  rows <- db_execute_query(
    paste(
      "SELECT a.user_id AS assigned_user_id FROM re_review_entity_connect c",
      "LEFT JOIN re_review_assignment a ON a.re_review_batch = c.re_review_batch",
      "WHERE c.re_review_entity_id = ?"
    ),
    list(re_review_entity_id),
    conn = conn
  )
  if (nrow(rows) == 0L) {
    stop_for_not_found("Re-review item not found.")
  }
  if (!curation_is_curator(user_role) && !(as.integer(user_id) %in% as.integer(rows$assigned_user_id))) {
    stop_for_forbidden("This re-review is not assigned to you.")
  }
  invisible(TRUE)
}
