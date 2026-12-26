# functions/re-review-batch-repository.R
#
# SQL for re-review batches as a whole. A batch is a number shared by the rows of
# re_review_entity_connect (its entities) and re_review_assignment (who works on
# it). re_review_batch_info adds the batch name and the archive marker; a batch
# without a row there has no name and is not archived.
#
# "Unassigned" does not mean "free to use": an archived or finished batch has no
# assignment either. Ask re_review_batch_state() or re_review_next_open_batch().

#' Insert one batch: its info row, its entities and an optional assignment
#'
#' The batch number is the next one unused in both tables. Two Curators creating
#' a batch at the same moment compute the same number; the primary key of
#' re_review_batch_info lets only one of them continue, so their entities are
#' never merged into one batch. Call it inside re_review_batch_transaction(),
#' which gives the other one a second try.
#'
#' @param entities Data frame with entity_id, status_id and review_id.
#' @param batch_name Batch name; NULL or "" stores a generated one.
#' @param user_id Integer id of the assignee, or NULL for an unassigned batch.
#' @param conn The open transaction connection.
#' @return Integer batch number.
#' @export
re_review_batch_insert <- function(entities, batch_name, user_id, conn) {
  if (is.null(batch_name) || is.na(batch_name) || !nzchar(trimws(batch_name))) {
    batch_name <- format(Sys.time(), "Batch %Y-%m-%d %H:%M")
  }
  batch_id <- as.integer(db_execute_query(
    paste(
      "SELECT GREATEST(",
      "(SELECT COALESCE(MAX(re_review_batch), 0) FROM re_review_entity_connect),",
      "(SELECT COALESCE(MAX(re_review_batch), 0) FROM re_review_batch_info)) + 1 AS next_batch"
    ),
    conn = conn
  )$next_batch[[1L]])

  db_execute_statement(
    "INSERT INTO re_review_batch_info (re_review_batch, batch_name) VALUES (?, ?)",
    list(batch_id, substr(trimws(batch_name), 1L, 255L)),
    conn = conn
  )
  re_review_batch_insert_entities(batch_id, entities, conn)
  if (!is.null(user_id)) {
    db_execute_statement(
      "INSERT INTO re_review_assignment (user_id, re_review_batch) VALUES (?, ?)",
      list(user_id, batch_id),
      conn = conn
    )
  }
  batch_id
}

#' Run a batch creation, trying again when its number was taken
#'
#' The second try starts from scratch: it sees the other batch, so it computes a
#' new number and selects its entities anew.
#'
#' @param fn Function(conn) that calls re_review_batch_insert().
#' @param pool Database connection pool.
#' @return Whatever `fn` returns, or list(status = 409, message) when the number
#'   was taken twice in a row.
#' @export
re_review_batch_transaction <- function(fn, pool) {
  for (attempt in 1:2) {
    taken <- FALSE
    result <- tryCatch(
      db_with_transaction(function(txn_conn) fn(txn_conn), pool_obj = pool),
      error = function(error) {
        # db_with_transaction() flattens the error class, the message survives.
        taken <<- grepl(
          "Duplicate entry .* for key '(re_review_batch_info\\.)?PRIMARY'", conditionMessage(error)
        )
        if (!taken) stop(error)
      }
    )
    if (!taken) {
      return(result)
    }
  }
  list(
    status = 409,
    message = "Other batches are being created right now. Nothing was created; please try again."
  )
}

#' Add untouched entity rows to a batch
#'
#' @inheritParams re_review_batch_insert
#' @param batch_id Integer batch number.
#' @return invisible(NULL)
#' @export
re_review_batch_insert_entities <- function(batch_id, entities, conn) {
  for (i in seq_len(nrow(entities))) {
    db_execute_statement(
      "INSERT INTO re_review_entity_connect
       (entity_id, re_review_batch, status_id, review_id,
        re_review_review_saved, re_review_status_saved, re_review_submitted, re_review_approved)
       VALUES (?, ?, ?, ?, 0, 0, 0, 0)",
      list(
        entities$entity_id[[i]], batch_id, entities$status_id[[i]], entities$review_id[[i]]
      ),
      conn = conn
    )
  }
  invisible(NULL)
}

#' What may be done with a batch
#'
#' @param batch_id Integer batch number.
#' @param conn Pool or connection.
#' @param for_update TRUE locks the batch's entity rows until the surrounding
#'   transaction ends, so nobody starts working on them meanwhile.
#' @return list(entity_count, started, assigned, archived). `started` is TRUE once
#'   any entity was saved, submitted, approved or refused.
#' @export
re_review_batch_state <- function(batch_id, conn, for_update = FALSE) {
  rows <- db_execute_query(
    paste0(
      "SELECT re_review_review_saved, re_review_status_saved, re_review_submitted,",
      " re_review_approved, re_review_refused",
      " FROM re_review_entity_connect WHERE re_review_batch = ?",
      if (for_update) " FOR UPDATE" else ""
    ),
    list(batch_id),
    conn = conn
  )
  flags <- db_execute_query(
    paste(
      "SELECT",
      "EXISTS(SELECT 1 FROM re_review_assignment WHERE re_review_batch = ?) AS assigned,",
      "EXISTS(SELECT 1 FROM re_review_batch_info",
      "WHERE re_review_batch = ? AND archived_at IS NOT NULL) AS archived"
    ),
    list(batch_id, batch_id),
    conn = conn
  )
  list(
    entity_count = nrow(rows),
    started = any(as.integer(unlist(rows)) == 1L, na.rm = TRUE),
    assigned = as.integer(flags$assigned[[1L]]) == 1L,
    archived = as.integer(flags$archived[[1L]]) == 1L
  )
}

#' Lowest-numbered batch that can be handed to a Reviewer
#'
#' Unassigned, not archived, and with at least one entity still to review.
#'
#' @param conn Pool or connection.
#' @return Integer batch number, or NA when there is none.
#' @export
re_review_next_open_batch <- function(conn) {
  result <- db_execute_query(
    paste(
      "SELECT MIN(c.re_review_batch) AS next_batch FROM re_review_entity_connect c",
      "WHERE COALESCE(c.re_review_approved, 0) = 0 AND COALESCE(c.re_review_submitted, 0) = 0",
      "AND c.re_review_refused = 0",
      "AND NOT EXISTS (SELECT 1 FROM re_review_assignment a",
      "WHERE a.re_review_batch = c.re_review_batch)",
      "AND NOT EXISTS (SELECT 1 FROM re_review_batch_info i",
      "WHERE i.re_review_batch = c.re_review_batch AND i.archived_at IS NOT NULL)"
    ),
    conn = conn
  )
  as.integer(result$next_batch[[1L]])
}

#' Batches nobody is assigned to that still have something to do
#'
#' Not archived, and with at least one entity that is not approved. It also lists
#' a batch whose entities are all submitted: unlike re_review_next_open_batch()
#' it does not offer work to a Reviewer, it shows Curators what needs an owner.
#'
#' @param conn Pool or connection.
#' @return Tibble(re_review_batch, batch_name).
#' @export
re_review_unassigned_batches <- function(conn) {
  db_execute_query(
    paste(
      "SELECT c.re_review_batch, MAX(i.batch_name) AS batch_name",
      "FROM re_review_entity_connect c",
      "LEFT JOIN re_review_batch_info i ON i.re_review_batch = c.re_review_batch",
      "WHERE COALESCE(c.re_review_approved, 0) = 0 AND i.archived_at IS NULL",
      "AND c.re_review_batch IS NOT NULL",
      "AND NOT EXISTS (SELECT 1 FROM re_review_assignment a",
      "WHERE a.re_review_batch = c.re_review_batch)",
      "GROUP BY c.re_review_batch"
    ),
    conn = conn
  )
}

#' Remove a batch's assignment and mark it as archived
#'
#' The entity rows stay for audit. Archiving twice keeps the first date.
#'
#' @param batch_id Integer batch number.
#' @param user_id Integer id of the user who archives it.
#' @param conn The open transaction connection.
#' @return invisible(NULL)
#' @export
re_review_batch_mark_archived <- function(batch_id, user_id, conn) {
  db_execute_statement(
    paste(
      "INSERT INTO re_review_batch_info (re_review_batch, archived_at, archived_by)",
      "VALUES (?, UTC_TIMESTAMP(), ?)",
      "ON DUPLICATE KEY UPDATE archived_by = IF(archived_at IS NULL, VALUES(archived_by), archived_by),",
      "archived_at = COALESCE(archived_at, VALUES(archived_at))"
    ),
    list(batch_id, user_id),
    conn = conn
  )
  db_execute_statement(
    "DELETE FROM re_review_assignment WHERE re_review_batch = ?",
    list(batch_id),
    conn = conn
  )
  invisible(NULL)
}
