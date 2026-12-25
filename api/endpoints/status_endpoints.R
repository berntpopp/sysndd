# api/endpoints/status_endpoints.R
#
# This file contains all Status-related endpoints, extracted from the
# original sysndd_plumber.R. It follows the Google R Style Guide
# conventions where possible.

## -------------------------------------------------------------------##
## Status endpoints
## -------------------------------------------------------------------##

#* Get the Status List
#*
#* Retrieves the status list for entities, optionally filtered by approval.
#*
#* # `Details`
#* Joins with user, gene/disease info, etc. to produce a wide table of statuses.
#*
#* # `Return`
#* Returns a list of statuses matching the filter_status_approved param.
#*
#* @tag status
#* @serializer json list(na="null")
#*
#* @param filter_status_approved Boolean for filtering by status_approved.
#*
#* @get /
function(req, res, filter_status_approved = FALSE) {
  require_role(req, res, "Reviewer")

  filter_status_approved <- as.logical(filter_status_approved)

  entity_status_categories_coll <- pool %>%
    tbl("ndd_entity_status_categories_list")

  user_table <- pool %>%
    tbl("user") %>%
    dplyr::select(user_id, user_name, user_role)

  non_alt_loci_set <- pool %>%
    tbl("non_alt_loci_set") %>%
    dplyr::select(hgnc_id, symbol)

  disease_ontology_set <- pool %>%
    tbl("disease_ontology_set") %>%
    dplyr::select(
      disease_ontology_id,
      disease_ontology_id_version,
      disease_ontology_name
    )

  mode_of_inheritance_list <- pool %>%
    tbl("mode_of_inheritance_list") %>%
    dplyr::select(-is_active, -sort)

  ndd_entity_status_approved_view <- pool %>%
    tbl("ndd_entity_status_approved_view") %>%
    dplyr::select(entity_id, status_approved, category_id)

  ndd_entity_status_categories_list <- pool %>%
    tbl("ndd_entity_status_categories_list")

  boolean_list <- pool %>%
    tbl("boolean_list")

  ndd_entity_tbl <- pool %>%
    tbl("ndd_entity") %>%
    left_join(non_alt_loci_set, by = c("hgnc_id")) %>%
    left_join(disease_ontology_set, by = c("disease_ontology_id_version")) %>%
    left_join(mode_of_inheritance_list, by = c("hpo_mode_of_inheritance_term")) %>%
    left_join(ndd_entity_status_approved_view, by = c("entity_id")) %>%
    left_join(ndd_entity_status_categories_list, by = c("category_id")) %>%
    left_join(boolean_list, by = c("ndd_phenotype" = "logical")) %>%
    dplyr::select(
      entity_id,
      hgnc_id,
      symbol,
      disease_ontology_id_version,
      disease_ontology_name,
      hpo_mode_of_inheritance_term,
      hpo_mode_of_inheritance_term_name
    )

  status_table_collected <- pool %>%
    tbl("ndd_entity_status") %>%
    inner_join(entity_status_categories_coll, by = c("category_id")) %>%
    left_join(user_table, by = c("status_user_id" = "user_id")) %>%
    left_join(user_table, by = c("approving_user_id" = "user_id")) %>%
    left_join(ndd_entity_tbl, by = c("entity_id")) %>%
    dplyr::filter(status_approved == filter_status_approved) %>%
    {
      if (!filter_status_approved) dplyr::filter(., is.na(approving_user_id)) else .
    } %>%
    collect() %>%
    dplyr::select(
      status_id,
      entity_id,
      hgnc_id,
      symbol,
      disease_ontology_id_version,
      disease_ontology_name,
      hpo_mode_of_inheritance_term,
      hpo_mode_of_inheritance_term_name,
      category,
      category_id,
      is_active,
      status_date,
      status_user_name = user_name.x,
      status_user_role = user_role.x,
      status_approved,
      approving_user_name = user_name.y,
      approving_user_role = user_role.y,
      approving_user_id,
      comment,
      problematic
    ) %>%
    arrange(entity_id, status_date) %>%
    group_by(entity_id) %>%
    mutate(duplicate = n()) %>%
    mutate(
      duplicate = case_when(
        duplicate == 1 ~ "no",
        TRUE ~ "yes"
      )
    ) %>%
    ungroup()

  # The live review of each listed entity, and the newest one still in play
  review_table <- curation_live_and_newest("review", status_table_collected$entity_id, pool)

  status_table_collected <- status_table_collected %>%
    left_join(review_table, by = c("entity_id"))

  status_table_collected
}


#* Get List of All Status
#*
#* Retrieves all status categories from ndd_entity_status_categories_list.
#*
#* # `Return`
#* Returns a paginated list of categories with links (navigation URLs),
#* meta (perPage, currentPage, totalPages), and data (actual status category records).
#*
#* NOTE: This static `_list` route MUST be declared BEFORE the dynamic
#* `/<status_id_requested>` route below. Plumber matches routes in declaration
#* order, so if the dynamic route came first it would capture `/status/_list`
#* (with status_id_requested = "_list") and — now that the dynamic route is
#* gated at Reviewer+ (#535 P0-1) — return 403 for this public vocabulary
#* endpoint. Declaring `_list` first keeps it publicly reachable.
#*
#* @tag status
#* @serializer json list(na="string")
#*
#* @param page_after Cursor after which entries are shown (default: 0).
#* @param page_size Page size in cursor pagination (default: "all").
#*
#* @response 200 OK. Returns paginated status categories.
#*
#* Public: returns only the status-category vocabulary (ndd_entity_status_categories_list);
#* no draft rows, curator identities, or approval state. Consumed by public entity-create option loaders.
#* @get _list
function(page_after = 0, page_size = "all") {
  status_list_collected <- pool %>%
    tbl("ndd_entity_status_categories_list") %>%
    arrange(category_id) %>%
    collect()

  # Apply pagination
  pagination_info <- generate_cursor_pag_inf_safe(
    status_list_collected,
    page_size,
    page_after,
    "category_id"
  )

  list(
    links = pagination_info$links,
    meta = pagination_info$meta,
    data = pagination_info$data
  )
}


#* Get Single Status by Status ID
#*
#* Retrieves detailed info for a specific status ID.
#*
#* # `Details`
#* Joins with user and status category tables.
#*
#* @tag status
#* @serializer json list(na="null")
#*
#* @param status_id_requested The ID of the status to retrieve.
#*
#* @response 200 OK. Returns the status data.
#*
#* @get /<status_id_requested>
function(req, res, status_id_requested) {
  require_role(req, res, "Reviewer")

  status_id_requested <- URLdecode(status_id_requested) %>%
    str_split(pattern = ",", simplify = TRUE) %>%
    str_replace_all(" ", "") %>%
    unique()

  sysndd_db_status_table <- pool %>%
    tbl("ndd_entity_status")

  user_table <- pool %>%
    tbl("user") %>%
    dplyr::select(user_id, user_name, user_role)

  entity_status_categories_coll <- pool %>%
    tbl("ndd_entity_status_categories_list")

  status_table_collected <- sysndd_db_status_table %>%
    dplyr::filter(status_id %in% status_id_requested) %>%
    inner_join(entity_status_categories_coll, by = c("category_id")) %>%
    left_join(user_table, by = c("status_user_id" = "user_id")) %>%
    left_join(user_table, by = c("approving_user_id" = "user_id")) %>%
    collect() %>%
    dplyr::select(
      status_id,
      entity_id,
      category,
      category_id,
      is_active,
      status_date,
      status_user_name = user_name.x,
      status_user_role = user_role.x,
      status_approved,
      approving_user_name = user_name.y,
      approving_user_role = user_role.y,
      comment,
      problematic
    ) %>%
    arrange(status_date)

  status_table_collected
}


#* Create or Update Entity Status
#*
#* Allows creating a new status or updating an existing one for a given entity.
#* Accessible by Admin, Curator, Reviewer.
#*
#* # `Details`
#* When `direct_approval=TRUE` the freshly written status is approved in the
#* same transaction (mirrors the entity-create direct-approval flow). Direct
#* approval is a Curator+ action, so the handler escalates the role gate to
#* Curator before approving; Reviewer callers that request direct approval are
#* rejected with 403.
#*
#* PUT updates a pending draft in place. A PUT on an APPROVED status never
#* changes that status: the edit is stored as a new pending status, and `entry`
#* in the response is the id to use for every later save. A Reviewer can only PUT
#* their own drafts and entities assigned to them for re-review, and only POST for
#* such a re-review (`re_review=true`).
#*
#* Only entity_id, status_id, category_id, problematic and comment are read from
#* status_json; approval fields in the body are ignored.
#*
#* @tag status
#* @serializer json list(na="string")
#*
#* @param re_review Boolean: links the saved draft to the entity's open re-review.
#* @param direct_approval Boolean for Curator+ direct approval. Defaults to FALSE.
#* @param re_review_entity_id Optional id of the re-review entry the save belongs
#*   to. Without it the entity's open entry assigned to the caller is used.
#*
#* @post /create
#* @put /update
function(req, res, re_review = FALSE, direct_approval = FALSE, re_review_entity_id = NULL) {
  require_role(req, res, "Reviewer")

  re_review <- as.logical(re_review)
  direct_approval <- as.logical(direct_approval)
  if (is.na(direct_approval)) direct_approval <- FALSE

  # Direct approval is a Curator+ action; never trust the client's flag alone.
  if (isTRUE(direct_approval)) {
    require_role(req, res, "Curator")
  }

  response <- svc_status_write(
    method = req$REQUEST_METHOD,
    status_data = req$argsBody$status_json,
    user_id = req$user_id,
    user_role = req$user_role,
    db = pool,
    re_review = re_review,
    re_review_entity_id = re_review_entity_id,
    direct_approval = direct_approval
  )

  res$status <- response$status
  return(response)
}


#* Approve Entity Status
#*
#* Allows Admin/Curator to approve a given status by status_id.
#*
#* # `Details`
#* TRUE makes the status the entity's live status and dismisses its other pending
#* statuses. FALSE dismisses it. `all` approves the newest pending status of every
#* entity; the older ones it dismissed are listed in `skipped`.
#* 409, and nothing changes, when it was already approved or dismissed.
#*
#* @tag status
#* @serializer json list(na="string")
#*
#* @response 200 OK.
#* @response 401 or 403 if not authenticated or unauthorized.
#*
#* @put /approve/<status_id_requested>
function(req, res, status_id_requested, status_ok = FALSE) {
  require_role(req, res, "Curator")

  status_ok <- as.logical(status_ok)
  submit_user_id <- req$user_id

  response_status_approve <- svc_approval_status_approve(
    status_id_requested,
    submit_user_id,
    status_ok,
    pool
  )
  res$status <- response_status_approve$status
  response_status_approve
}
