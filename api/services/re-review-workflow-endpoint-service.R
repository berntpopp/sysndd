# api/services/re-review-workflow-endpoint-service.R
#
# Endpoint-orchestration layer for the MUTATING re-review endpoints:
# lifecycle (submit/unsubmit/refuse/approve) and batch/assignment/
# recalculation management. Extracted from api/endpoints/re_review_endpoints.R
# (#346) to bring the endpoint file under the 600-line ceiling.
#
# These functions wrap the existing domain services in
# re-review-service.R / re-review-refusal-service.R / status-repository.R /
# review-repository.R; the Reviewer/Curator role gates stay route-local in
# the endpoint file. A couple of handlers (svc_re_review_approve,
# svc_re_review_batch_assign, svc_re_review_batch_unassign) accept `res` and
# set `res$status` directly on their non-200 path, matching the same
# reference-semantics idiom already used by
# api/functions/llm-endpoint-helpers.R and
# api/functions/publication-endpoint-helpers.R — Plumber's response object
# is mutable, so this preserves the exact original response body shape
# (no injected "status" key) without inventing a new envelope convention.

#' `PUT submit` body: build + run the parameterized re-review submit UPDATE.
#'
#' Preserves the security-critical allowlist: only columns surviving
#' `re_review_filter_submit_fields()` (SECURITY #2) reach the SET clause,
#' and params are `unname()`d for the anonymous `?` placeholders.
#'
#' A Reviewer may submit only rows assigned to them, and may not take a
#' submission back: that is the Curator-gated `unsubmit` route.
svc_re_review_submit <- function(submit_data, user_id, user_role) {
  fields_to_update <- names(submit_data)[names(submit_data) != "re_review_entity_id"]
  fields_to_update <- re_review_filter_submit_fields(fields_to_update)
  re_review_require_access(submit_data$re_review_entity_id, user_id, user_role)

  submitting <- isTRUE(suppressWarnings(as.integer(submit_data$re_review_submitted)) == 1L)
  if (!submitting && !curation_is_curator(user_role)) {
    stop_for_forbidden("Only a Curator can take back a submitted re-review.")
  }

  # #708: only a saved review is submittable (saving it unchanged records
  # "checked, nothing to change"). The flag only ever goes 0 -> 1, so this
  # check-then-write cannot race into a wrong submit.
  if (submitting) {
    saved <- db_execute_query(
      "SELECT re_review_review_saved FROM re_review_entity_connect WHERE re_review_entity_id = ?",
      list(submit_data$re_review_entity_id)
    )
    if (nrow(saved) > 0 && !isTRUE(as.integer(saved$re_review_review_saved[1]) == 1L)) {
      stop_for_bad_request("Save the entity review before submitting it.")
    }
  }

  set_clause <- paste(paste0(fields_to_update, " = ?"), collapse = ", ")
  sql <- paste0("UPDATE re_review_entity_connect SET ", set_clause, " WHERE re_review_entity_id = ?")

  params <- unname(c(as.list(submit_data[fields_to_update]), list(submit_data$re_review_entity_id)))

  db_execute_statement(sql, params)
}

#' `PUT unsubmit/<id>` body: reset `re_review_submitted` to 0.
svc_re_review_unsubmit <- function(re_review_id) {
  re_review_id <- as.integer(re_review_id)
  db_execute_statement(
    "UPDATE re_review_entity_connect SET re_review_submitted = 0 WHERE re_review_entity_id = ?",
    list(re_review_id)
  )
}

#' `PUT refuse/<id>` body: validate id, delegate to
#' `refuse_re_review_entity()`, and map a non-200 service result to the
#' matching classed RFC 9457 error. A Reviewer may refuse only rows assigned to
#' them.
svc_re_review_refuse <- function(re_review_id, user_id, user_role, reason) {
  re_review_id <- as.integer(re_review_id)
  if (is.na(re_review_id)) {
    stop_for_bad_request("re_review_id must be an integer")
  }
  re_review_require_access(re_review_id, user_id, user_role, conn = pool)

  result <- refuse_re_review_entity(
    re_review_entity_id = re_review_id,
    user_id = user_id,
    reason = reason,
    pool = pool
  )
  stop_for_rereview_result_error(result)

  list(message = result$message, entry = result$entry)
}

#' `PUT refuse/clear/<id>` body: validate id, delegate to
#' `clear_re_review_refusal()`.
svc_re_review_refuse_clear <- function(re_review_id) {
  re_review_id <- as.integer(re_review_id)
  if (is.na(re_review_id)) {
    stop_for_bad_request("re_review_id must be an integer")
  }

  result <- clear_re_review_refusal(re_review_entity_id = re_review_id, pool = pool)
  stop_for_rereview_result_error(result)

  list(message = result$message, entry = result$entry)
}

#' `PUT approve/<id>` body: approve the ticked parts of one re-review.
#'
#' TRUE approves that part. FALSE or missing leaves it untouched: an unticked
#' switch means "not decided here", never "take the live record down". Drafts are
#' dismissed on the approval pages, which say so.
#'
#' A ticked part whose draft a Curator has already dismissed gives a 409 and
#' changes nothing: the draft lost against another decision, and publishing it
#' now would undo that one.
#'
#' Both parts, their provenance and the re-review flag commit together.
svc_re_review_approve <- function(re_review_id, status_ok, review_ok, user_id, res, pool) {
  status_ok <- isTRUE(as.logical(status_ok))
  review_ok <- isTRUE(as.logical(review_ok))
  re_review_id <- suppressWarnings(as.integer(re_review_id))
  if (length(re_review_id) != 1L || is.na(re_review_id)) {
    stop_for_bad_request("re_review_id must be an integer")
  }
  if (!status_ok && !review_ok) {
    stop_for_bad_request("Select the review, the status or both to approve.")
  }

  # Read before the transaction so its first statement can be the entity lock.
  found <- db_execute_query(
    "SELECT entity_id FROM re_review_entity_connect WHERE re_review_entity_id = ?",
    list(re_review_id),
    conn = pool
  )
  if (nrow(found) == 0) {
    res$status <- 404L
    return(list(error = "Re-review record not found"))
  }

  conflict <- db_write_transaction(pool, "re_review_approve", fn = function(conn) {
    curation_lock_entities(found$entity_id, conn)
    row <- db_execute_query(
      paste(
        "SELECT review_id, status_id, re_review_approved FROM re_review_entity_connect",
        "WHERE re_review_entity_id = ? FOR UPDATE"
      ),
      list(re_review_id),
      conn = conn
    )
    # A finished re-review must not be replayed: its review or status may have
    # been replaced by newer curation since.
    if (nrow(row) == 0L || isTRUE(as.integer(row$re_review_approved[[1L]]) == 1L)) {
      return("This re-review has already been approved.")
    }

    # Before any write, so that a refusal leaves the other part alone too.
    parts <- c("review", "status")[c(review_ok, status_ok)]
    dismissed <- parts[vapply(parts, function(kind) {
      row_id <- row[[paste0(kind, "_id")]][[1L]]
      !is.na(row_id) && curation_is_dismissed(kind, row_id, conn)
    }, logical(1))]
    if (length(dismissed) > 0L) {
      return(paste0(
        "The ", paste(dismissed, collapse = " and the "), " draft of this re-review was already ",
        "dismissed, for example because another edit of this entity was approved. Nothing was ",
        "changed. Open the draft here and save it again to put it back up for a decision; then ",
        "approve it here or dismiss it on the approval page. Or approve only the other part."
      ))
    }

    # Through the approval SERVICES, not the repositories (#612): approving a
    # re-review publishes a term set exactly like any other approval, so it must
    # run the same provenance reconciliation in the same transaction.
    #
    # A part the Reviewer did not change is still linked to the row that was live
    # when the batch was created. Newer curation may have replaced that row since,
    # so approving it again would silently bring the old one back. It only closes
    # the re-review.
    approve_part <- function(kind, approve_fn) {
      row_id <- row[[paste0(kind, "_id")]][[1L]]
      if (is.na(row_id)) {
        stop_for_bad_request(paste0("This re-review has no ", kind, " to approve."))
      }
      if (curation_is_approved(kind, row_id, conn)) {
        sync_args <- list(
          approving_user_id = user_id, conn = conn, entity_ids = found$entity_id
        )
        sync_args[[paste0(kind, "_ids")]] <- row_id
        do.call(sync_rereview_approval, sync_args)
      } else {
        approve_fn(row_id, user_id, approve = TRUE, pool = conn)
      }
    }
    if (status_ok) approve_part("status", svc_approval_status_approve)
    if (review_ok) approve_part("review", svc_approval_review_approve)
    NULL
  })

  if (!is.null(conflict)) {
    res$status <- 409L
    return(list(error = conflict))
  }

  parts <- c("review", "status")[c(review_ok, status_ok)]
  list(
    message = paste0("Re-review approved successfully (", paste(parts, collapse = " and "), ")."),
    review_approved = review_ok,
    status_approved = status_ok
  )
}

#' `GET batch/apply` body: email curators a new-batch request on behalf
#' of the requesting reviewer.
svc_re_review_batch_apply <- function(user_id, pool) {
  user_table <- pool %>%
    tbl("user") %>%
    collect()

  user_info <- user_table %>%
    dplyr::filter(user_id == !!user_id) %>%
    dplyr::select(user_id, user_name, email, orcid)

  curator_mail <- user_table %>%
    dplyr::filter(user_role == "Curator") %>%
    pull(email)

  email_html <- email_rereview_request(
    user_info = list(
      user_name = user_info$user_name,
      email = user_info$email,
      orcid = user_info$orcid %||% ""
    )
  )

  send_noreply_email(
    email_body = email_html,
    email_subject = "SysNDD Re-Review Batch Request Submitted",
    email_recipient = user_info$email,
    email_blind_copy = curator_mail,
    html_content = TRUE
  )
}

#' `PUT batch/assign` body: assign the next available (unassigned) batch
#' to a user and email them.
svc_re_review_batch_assign <- function(user_id_assign, res, pool) {
  user_info <- pool %>%
    tbl("user") %>%
    dplyr::select(user_id, user_name, email, approved) %>%
    dplyr::filter(user_id == user_id_assign) %>%
    collect()

  user_id_assign_exists <- as.logical(length(user_info$user_id))

  if (!user_id_assign_exists) {
    res$status <- 409
    return(list(error = "User account does not exist."))
  }

  re_review_batch_next <- re_review_next_open_batch(pool)

  if (is.na(re_review_batch_next)) {
    res$status <- 409
    return(list(error = "No available batches to assign."))
  }

  entity_count <- pool %>%
    tbl("re_review_entity_connect") %>%
    dplyr::filter(re_review_batch == re_review_batch_next) %>%
    summarize(n = n()) %>%
    collect() %>%
    pull(n)

  db_execute_statement(
    "INSERT INTO re_review_assignment (user_id, re_review_batch) VALUES (?, ?)",
    list(user_id_assign, re_review_batch_next)
  )

  email_html <- email_batch_assigned(
    user_info = list(
      user_name = user_info$user_name,
      email = user_info$email
    ),
    batch_info = list(
      batch_number = re_review_batch_next,
      entity_count = entity_count
    ),
    review_url = paste0(dw$base_url, "/ReReview")
  )

  send_noreply_email(
    email_body = email_html,
    email_subject = "SysNDD Re-Review Batch Assigned",
    email_recipient = user_info$email,
    email_blind_copy = "curator@sysndd.org",
    html_content = TRUE
  )

  list(
    message = "Batch assigned successfully.",
    batch_number = re_review_batch_next,
    entity_count = entity_count
  )
}

#' `DELETE batch/unassign` body: remove an existing batch assignment.
svc_re_review_batch_unassign <- function(re_review_batch, res, pool) {
  re_review_batch_unassign <- as.integer(re_review_batch)

  re_review_assignment_table <- pool %>%
    tbl("re_review_assignment") %>%
    dplyr::select(re_review_batch) %>%
    dplyr::filter(re_review_batch == re_review_batch_unassign) %>%
    collect()

  re_review_batch_unassign_ex <- as.logical(
    length(re_review_assignment_table$re_review_batch)
  )

  if (!re_review_batch_unassign_ex) {
    res$status <- 409
    return(list(error = "Batch does not exist."))
  }

  db_execute_statement(
    "DELETE FROM re_review_assignment WHERE re_review_batch = ?",
    list(re_review_batch_unassign)
  )
}

#' Shared criteria mapping for `batch/create`, `batch/preview`, and
#' `batch/recalculate` request bodies. Pure (no I/O).
svc_re_review_extract_criteria <- function(body) {
  list(
    date_range = body$date_range,
    gene_list = body$gene_list,
    status_filter = body$status_filter,
    disease_id = body$disease_id,
    batch_size = body$batch_size %||% 20L
  )
}

#' `POST batch/create` body.
svc_re_review_batch_create <- function(body, pool) {
  criteria <- svc_re_review_extract_criteria(body)
  batch_create(criteria, body$assigned_user_id, body$batch_name, pool)
}

#' `POST batch/preview` body.
svc_re_review_batch_preview <- function(body, pool) {
  criteria <- svc_re_review_extract_criteria(body)
  batch_preview(criteria, criteria$batch_size, pool)
}

#' `PUT batch/reassign` body.
svc_re_review_batch_reassign <- function(re_review_batch, user_id, pool) {
  batch_reassign(as.integer(re_review_batch), as.integer(user_id), pool)
}

#' `PUT batch/archive` body.
svc_re_review_batch_archive <- function(re_review_batch, user_id, pool) {
  batch_archive(as.integer(re_review_batch), user_id, pool)
}

#' `PUT entities/assign` body: validate the required fields, then
#' delegate to `entity_assign()`.
svc_re_review_entities_assign <- function(body, pool) {
  entity_ids <- body$entity_ids
  user_id <- body$user_id
  batch_name <- body$batch_name

  if (is.null(entity_ids) || length(entity_ids) == 0) {
    return(list(status = 400L, message = "entity_ids is required and must not be empty"))
  }
  if (is.null(user_id)) {
    return(list(status = 400L, message = "user_id is required"))
  }

  entity_assign(as.integer(entity_ids), as.integer(user_id), batch_name, pool)
}

#' `PUT batch/recalculate` body.
svc_re_review_batch_recalculate <- function(body, pool) {
  batch_id <- body$re_review_batch
  criteria <- svc_re_review_extract_criteria(body)

  if (is.null(batch_id)) {
    return(list(status = 400L, message = "re_review_batch is required"))
  }

  batch_recalculate(as.integer(batch_id), criteria, pool)
}
