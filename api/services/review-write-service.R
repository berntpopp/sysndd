# Focused review-save coordinator.
#
# Phase A prepares and validates without a write transaction. Phase B performs
# every review-related mutation on one connection, so a late join failure rolls
# back the review, all joins, the re-review marker, and optional approval.
#
# A PUT never changes an approved review: curation_resolve_target()
# (functions/curation-write-target.R) turns it into a new pending review and
# keeps updating pending drafts in place. Payload parsing lives in
# functions/review-write-payload.R.

review_write_validate_required <- function(value, field) {
  if (is.null(value) || length(value) != 1L || is.na(value) ||
      (is.character(value) && !nzchar(trimws(value)))) {
    stop_for_bad_request(paste0(field, " is required."))
  }
  invisible(TRUE)
}

review_write_validate_lookup_ids <- function(ids, table, column, db) {
  if (length(ids) == 0L) {
    return(invisible(TRUE))
  }

  ids <- unique(as.character(ids))
  placeholders <- paste(rep("?", length(ids)), collapse = ", ")
  found <- db_execute_query(
    paste0("SELECT ", column, " FROM ", table, " WHERE ", column, " IN (", placeholders, ")"),
    as.list(ids),
    conn = db
  )[[column]]
  invalid <- setdiff(ids, as.character(found))
  if (length(invalid) > 0L) {
    stop_for_bad_request(
      paste0(column, " contains unknown ontology identifier(s): ", paste(invalid, collapse = ", "))
    )
  }

  invisible(TRUE)
}

review_write_prepare <- function(method, review_data, publications,
                                 phenotypes, variation_ontology,
                                 review_user_id, db) {
  method <- toupper(as.character(method))
  if (!method %in% c("POST", "PUT")) {
    stop_for_bad_request("Review write method must be POST or PUT.")
  }

  review_write_validate_required(review_data$entity_id, "entity_id")
  review_write_validate_required(review_data$synopsis, "synopsis")
  review_write_validate_required(review_user_id, "review_user_id")
  if (identical(method, "PUT")) {
    review_write_validate_required(review_data$review_id, "review_id")
  }

  # Read the provenance actions off the RAW payload BEFORE normalization
  # discards every field except (vario_id, modifier_id).
  variation_provenance_actions <- review_write_extract_provenance_actions(variation_ontology)

  phenotypes <- review_write_normalize_ontology(phenotypes, "phenotype_id")
  variation_ontology <- review_write_normalize_ontology(variation_ontology, "vario_id")
  review_write_validate_lookup_ids(
    phenotypes$phenotype_id, "phenotype_list", "phenotype_id", db
  )
  review_write_validate_lookup_ids(
    variation_ontology$vario_id, "variation_ontology_list", "vario_id", db
  )
  review_write_validate_lookup_ids(
    phenotypes$modifier_id, "modifier_list", "modifier_id", db
  )
  review_write_validate_lookup_ids(
    variation_ontology$modifier_id, "modifier_list", "modifier_id", db
  )

  if (identical(method, "PUT")) {
    owner <- db_execute_query(
      "SELECT entity_id FROM ndd_entity_review WHERE review_id = ?",
      list(as.integer(review_data$review_id)),
      conn = db
    )
    if (nrow(owner) != 1L || owner$entity_id[[1L]] != as.integer(review_data$entity_id)) {
      stop_for_bad_request("review_id does not belong to entity_id.")
    }
  }

  publications <- publication_write_classify_genereviews(publications)
  prepared_publications <- tryCatch(
    publication_write_prepare(publications, db = db),
    publication_fetch_error = function(error) {
      stop_for_bad_request(error$message)
    }
  )

  review_data$entity_id <- as.integer(review_data$entity_id)
  review_data$review_user_id <- as.integer(review_user_id)
  if (!is.null(review_data$review_id)) {
    review_data$review_id <- as.integer(review_data$review_id)
  }

  list(
    method = method,
    review_data = review_data,
    publications = tibble::as_tibble(publications),
    prepared_publications = prepared_publications,
    phenotypes = phenotypes,
    variation_ontology = variation_ontology,
    variation_provenance_actions = variation_provenance_actions
  )
}

#' Does this save determine the entity's publicly served variation-ontology set?
#'
#' Provenance assertions are entity-scoped, but the terms the public sees come
#' from the PRIMARY APPROVED review. Only a save that IS (or is about to become)
#' that review may reject an omitted term's assertion; a Reviewer's draft omission
#' says nothing about the served set, and acting on it would suppress provenance
#' for terms the approved review is still serving -- making them read as
#' curator-authored. See variation_provenance_plan_reconciliation()'s
#' @param apply_rejections for the full rule.
#'
#' TRUE when either:
#'   * `direct_approval` is TRUE -- the handler escalates to Curator and approves
#'     this review in the same transaction, so it becomes the served set. (This is
#'     also the case where rejection is unsurprising: a payload that omits
#'     `variation_ontology` already wipes the connect rows via
#'     `variation_ontology_replace_for_review()` with zero rows.)
#'   * the review row just written is already `is_primary = 1 AND
#'     review_approved = 1` -- i.e. a PUT editing the live served review.
#'
#' Read on `txn_conn` so it observes this transaction's own write. The repo's
#' canonical gate is `primary_approved_reviews()` (functions/review-repository.R);
#' a direct single-row read is used here because it must be transaction-local and
#' scoped to exactly the review being saved.
#'
#' @keywords internal
review_write_save_determines_served_set <- function(review_id, direct_approval, conn) {
  if (isTRUE(direct_approval)) {
    return(TRUE)
  }

  row <- db_execute_query(
    "SELECT is_primary, review_approved FROM ndd_entity_review WHERE review_id = ?",
    list(as.integer(review_id)),
    conn = conn
  )
  if (is.null(row) || nrow(row) != 1L) {
    return(FALSE)
  }

  # A NULL/NA in either column is not an approval; fall to FALSE (leave the
  # assertion alone), which is the non-destructive direction.
  isTRUE(as.integer(row$is_primary[[1L]]) == 1L) &&
    isTRUE(as.integer(row$review_approved[[1L]]) == 1L)
}

#' Project a raw review request body to the columns a save may write
#'
#' `prepared$review_data` is the request body verbatim -- `req$argsBody$review_json`
#' (endpoints/review_endpoints.R) -- so besides `synopsis`/`comment` it ALWAYS
#' carries `literature`, `phenotypes` and `variation_ontology`, plus anything else
#' a client chooses to send. Handing that whole object to a repository write was
#' #613: `review_create()` INSERTs `is_primary`, `review_approved` and
#' `approving_user_id` whenever the record carries them (entity rename needs
#' that), so a Reviewer could publish an approved primary review without the
#' Curator gate that `/api/review/approve` enforces. Approval state belongs to
#' the approval path alone (`review_approve()`, which `direct_approval` runs after
#' the row exists), never to a submission. Do not add a column here without an
#' authorization story for it.
#'
#' Only keys actually PRESENT are returned, and a JSON `null` counts as absent:
#' an update then leaves the stored comment untouched, and a create falls to the
#' column default. An empty projection is unreachable: `review_write_prepare()`
#' rejects a blank `synopsis` with a 400.
#'
#' @param review_data Raw review request body (named list).
#' @return Named list containing only the present, writable columns.
#' @keywords internal
review_write_updatable_review_fields <- function(review_data) {
  purrr::compact(review_data[intersect(c("synopsis", "comment"), names(review_data))])
}

#' @rdname review_write_updatable_review_fields
#' @keywords internal
review_write_creatable_review_fields <- function(review_data) {
  purrr::compact(review_data[
    intersect(c("entity_id", "review_user_id", "synopsis", "comment"), names(review_data))
  ])
}

#' Write the review row itself and say whether its join rows are new
#'
#' @return list(review_id, is_new, message)
#' @keywords internal
review_write_store_row <- function(prepared, link, user_role, review_user_id, txn_conn) {
  fields <- review_write_creatable_review_fields(prepared$review_data)

  if (identical(prepared$method, "POST")) {
    curation_require_may_create(link, user_role)
    return(list(
      review_id = review_create(fields, conn = txn_conn),
      is_new = TRUE, message = "OK. Review created."
    ))
  }

  target <- curation_resolve_target(
    "review", prepared$review_data$entity_id, prepared$review_data$review_id,
    link, review_user_id, user_role, txn_conn
  )
  if (identical(target$action, "fork")) {
    # A comment the client left out keeps its stored value on an update, so the
    # new draft inherits it too.
    if (is.null(fields$comment)) fields$comment <- target$row$comment[[1L]]
    return(list(
      review_id = review_create(fields, conn = txn_conn),
      is_new = TRUE,
      message = "OK. Review saved as a new draft; the approved review is unchanged."
    ))
  }

  review_update(
    target$row_id,
    review_write_updatable_review_fields(prepared$review_data),
    conn = txn_conn
  )
  list(review_id = target$row_id, is_new = FALSE, message = "OK. Review updated.")
}

review_write_mutate <- function(prepared, txn_conn, re_review,
                                direct_approval, review_user_id,
                                user_role = NULL, re_review_entity_id = NULL) {
  entity_id <- prepared$review_data$entity_id
  # First statement of the transaction, see curation_lock_entities().
  curation_lock_entities(entity_id, txn_conn)

  link <- if (isTRUE(re_review)) {
    re_review_find_link(
      "review", entity_id, prepared$review_data$review_id, review_user_id, user_role,
      txn_conn, re_review_entity_id = re_review_entity_id
    )
  }

  publication_write_persist(prepared$prepared_publications, conn = txn_conn)

  stored <- review_write_store_row(prepared, link, user_role, review_user_id, txn_conn)
  review_id <- as.integer(stored$review_id)

  if (stored$is_new) {
    if (nrow(prepared$publications) > 0L) {
      publication_connect_to_review(review_id, entity_id, prepared$publications, conn = txn_conn)
    }
    phenotype_connect_to_review(review_id, entity_id, prepared$phenotypes, conn = txn_conn)
    variation_ontology_connect_to_review(
      review_id, entity_id, prepared$variation_ontology, conn = txn_conn
    )
  } else {
    # An empty submission is a removal, so the replace functions also run for
    # zero rows.
    publications <- prepared$publications
    if (nrow(publications) == 0L) {
      publications <- tibble::tibble(publication_id = character(), publication_type = character())
    }
    publication_replace_for_review(review_id, entity_id, publications, conn = txn_conn)
    phenotype_replace_for_review(review_id, entity_id, prepared$phenotypes, conn = txn_conn)
    variation_ontology_replace_for_review(
      review_id, entity_id, prepared$variation_ontology, conn = txn_conn
    )
  }

  # Reconcile the entity's provenance assertions against what was actually
  # submitted, on the SAME transaction connection as the curated writes above,
  # so a later failure rolls the state transitions back with everything else.
  #
  # Assertions are entity-scoped and public: a transition here is visible at
  # once, also when the review itself stays a draft. So only a Curator, or the
  # Reviewer working on an open re-review of this entity, may cause one. For
  # anybody else the draft is stored and the assertions stay as they are; the
  # approval of that draft reconciles them
  # (variation_provenance_reconcile_on_approval()).
  #
  # CONFIRMATIONS apply on every such save, drafts included. REJECTIONS apply
  # only when this save determines
  # the served term set, so a Reviewer's draft omission cannot suppress
  # provenance for terms the approved review is still serving. The predicate is
  # evaluated HERE (not inside the planner, which stays pure) and after the
  # review row is written, so it observes this transaction's own state.
  #
  # Deliberately NOT exists()-guarded. A missing module must fail loudly rather
  # than silently skip reconciliation, which would silently restore the #608
  # laundering bug; the registration is locked by a static test guard.
  if (curation_is_curator(user_role) || !is.null(link)) {
    variation_provenance_reconcile_for_review(
      entity_id = entity_id,
      submitted = prepared$variation_ontology,
      actions = prepared$variation_provenance_actions,
      review_user_id = review_user_id,
      conn = txn_conn,
      apply_rejections = review_write_save_determines_served_set(
        review_id, direct_approval, txn_conn
      )
    )
  }

  if (!is.null(link)) {
    re_review_link_saved_row("review", link$re_review_entity_id, review_id, txn_conn)
  }
  if (isTRUE(direct_approval)) {
    review_approve(review_id, review_user_id, approved = TRUE, conn = txn_conn)
  }

  list(review_id = review_id, message = stored$message)
}

review_write_run_mutation <- function(prepared, db, mutation_fn,
                                      transaction_runner = db_with_transaction) {
  # Pool -> a real transaction; caller-owned DBIConnection (notably
  # with_test_db_transaction()) -> a SAVEPOINT, because RMariaDB has no nested
  # transaction. That decision now lives in db_with_savepoint_or_transaction()
  # (functions/db-transaction-scope.R), which the approval path and the curation
  # queue share; the savepoint NAME is unchanged. db_write_transaction() keeps
  # the 400/403/404 raised under the row locks from turning into a 500.
  db_write_transaction(
    db, "review_write_mutation",
    fn = function(txn_conn) mutation_fn(prepared, txn_conn),
    transaction_runner = transaction_runner
  )
}

#' Create or update a review with its publications, phenotypes and terms
#'
#' @param method "POST" creates a review. "PUT" updates the pending draft
#'   `review_data$review_id`; when that review is approved, the edit is stored as
#'   a new pending review instead.
#' @param re_review TRUE links the saved draft to the caller's open re-review row.
#' @param re_review_entity_id Optional id of that row; without it the entity's
#'   open row is used.
#' @param user_role Role of the authenticated user. NULL gets the Reviewer rules.
#' @return list(status, message, entry = tibble(review_id)). `review_id` is the id
#'   to use for every later save; it differs from the submitted id after a fork.
#' @export
svc_review_write <- function(method, review_data, publications = tibble::tibble(),
                             phenotypes = tibble::tibble(),
                             variation_ontology = tibble::tibble(),
                             re_review = FALSE, direct_approval = FALSE,
                             review_user_id, db,
                             user_role = NULL, re_review_entity_id = NULL,
                             prepare_fn = review_write_prepare,
                             mutation_fn = review_write_mutate,
                             transaction_runner = db_with_transaction) {
  # Keep client-visible ontology-shape failures ahead of every injectable
  # preparation step, external lookup, and transaction boundary.
  review_write_normalize_ontology(phenotypes, "phenotype_id")
  review_write_normalize_ontology(variation_ontology, "vario_id")

  prepared <- prepare_fn(
    method = method,
    review_data = review_data,
    publications = publications,
    phenotypes = phenotypes,
    variation_ontology = variation_ontology,
    review_user_id = review_user_id,
    db = db
  )
  result <- review_write_run_mutation(
    prepared = prepared,
    db = db,
    mutation_fn = function(prepared_data, txn_conn) {
      mutation_fn(
        prepared_data,
        txn_conn,
        re_review = re_review,
        direct_approval = direct_approval,
        review_user_id = review_user_id,
        user_role = user_role,
        re_review_entity_id = re_review_entity_id
      )
    },
    transaction_runner = transaction_runner
  )

  list(
    status = 200L,
    message = as.character(if (is.null(result$message)) "OK. Review stored." else result$message),
    entry = tibble::tibble(review_id = as.integer(result$review_id))
  )
}
