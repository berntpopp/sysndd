# Entity Read Endpoint Service for SysNDD API
#
# Public read logic extracted from endpoints/entity_endpoints.R (#346, Wave 3).
# Two layers, split for testability:
#   - "shape" functions are PURE: given already-collected/filtered tibbles they
#     do field selection, cursor pagination, and fspec/meta/link assembly, with
#     no pool/DB access, so they run as ordinary host unit tests.
#   - "query"/detail functions are the DB-touching orchestrators that mirror the
#     original endpoint bodies line-for-line (same query order, same
#     current_review branches) and delegate the pure part to the shape helpers.
#
# Public-read approved-review gate (#3): every read below that is
# current_review-branch-aware sources rows through primary_approved_reviews()
# (is_primary = 1 AND review_approved = 1) for the "current" branch, and takes
# a caller-supplied `approved_review_ids` (also sourced from
# primary_approved_reviews()) for the legacy current_review = FALSE branch.
# The entity_endpoints.R shells keep computing that approved_review_ids gate
# inline (see AGENTS.md / test-unit-public-approved-review-guard.R) so the
# gate stays visible at the endpoint layer; never accept an unfiltered
# review_id set here as a substitute.

#' Coerce the `compact` query param to a real boolean
#'
#' Plumber returns scalars as length-1 character vectors (or a bare logical
#' when called in-process), so this normalizes any of those shapes the same
#' way the original inline `entity_endpoints.R` list handler did.
#'
#' @param compact Raw `compact` query param value.
#' @return Logical.
#' @export
svc_entity_compact_flag <- function(compact) {
  isTRUE(tolower(as.character(compact[[1]])) %in% c("true", "1", "yes"))
}


#' Shape a collected entity page into the `GET /entity` response body
#'
#' Pure post-processing: field selection, cursor pagination, and fspec/meta/
#' link assembly. Takes tibbles that have already been fetched (and, for the
#' default path, sorted + filtered) so it is unit-testable without a pool.
#' `meta$executionTime` is left as `NA_character_`; the DB-touching caller
#' (`svc_entity_list_query`) overwrites it with the end-to-end elapsed time so
#' the reported duration still covers the DB fetch, matching prior behavior.
#'
#' @param sysndd_db_disease_table Already sorted + filtered entity tibble
#'   (the working/paged set).
#' @param ndd_entity_view Already-collected, unfiltered entity view tibble
#'   (used for the global fspec in default mode; ignored in compact mode).
#' @param sort,filter,fields,page_after,page_size,fspec Same-named query
#'   params as the `GET /` endpoint.
#' @param is_compact Logical, pre-coerced compact flag
#'   (see `svc_entity_compact_flag()`).
#' @param api_base_url Base URL used to build pagination links.
#' @return `list(links, meta, data)`.
#' @export
svc_entity_shape_entity_page <- function(sysndd_db_disease_table, ndd_entity_view,
                                          sort, filter, fields, page_after, page_size,
                                          fspec, is_compact, api_base_url) {
  sysndd_db_disease_table <- select_tibble_fields(
    sysndd_db_disease_table,
    fields,
    "entity_id"
  )

  disease_table_pagination_info <- generate_cursor_pag_inf(
    sysndd_db_disease_table,
    page_size,
    page_after,
    "entity_id"
  )

  # In compact mode the filtered set IS the working set, so global counts and
  # filtered counts coincide. In default mode keep the global+filtered split
  # so the dropdowns can show "X of Y" totals when the user is filtering.
  sysndd_db_disease_table_fspec <- generate_tibble_fspec_mem(
    sysndd_db_disease_table,
    fspec
  )
  if (is_compact) {
    disease_table_fspec <- sysndd_db_disease_table_fspec
    disease_table_fspec$fspec <- disease_table_fspec$fspec %>%
      dplyr::mutate(count_filtered = count)
  } else {
    disease_table_fspec <- generate_tibble_fspec_mem(
      ndd_entity_view,
      fspec
    )
    disease_table_fspec <- fspec_merge_filtered_counts(
      disease_table_fspec,
      sysndd_db_disease_table_fspec
    )
  }

  meta <- disease_table_pagination_info$meta %>%
    add_column(
      tibble::as_tibble(list(
        "sort" = sort,
        "filter" = filter,
        "fields" = fields,
        "fspec" = disease_table_fspec,
        "executionTime" = NA_character_
      ))
    )

  links <- build_cursor_links(
    disease_table_pagination_info$links, "/entity/", sort, filter, fields,
    api_base_url = api_base_url
  )

  list(
    links = links,
    meta = meta,
    data = disease_table_pagination_info$data
  )
}


#' `GET /entity` cursor-paginated entity list — DB-touching orchestrator
#'
#' Mirrors the original inline handler: derives the sort/filter allowlist,
#' pushes a compact-mode filter to SQL when safe (fast path), otherwise
#' collects the full view and filters in R, sorts, then delegates shaping to
#' `svc_entity_shape_entity_page()`. Clauses on `vario_id` are resolved to
#' entity ids first (`vario_filter_expression()`), so they combine with other
#' clauses in and()/or()/not() like any column.
#'
#' @param sort,filter,fields,page_after,page_size,fspec,compact Same-named
#'   query params as the `GET /` endpoint.
#' @param pool Database connection pool.
#' @param api_base_url Base URL used to build pagination links; defaults to
#'   the running API's `dw$api_base_url` when available (call-time default,
#'   mirrors the `.cache_fingerprint` pattern) so callers don't need to pass
#'   it explicitly.
#' @return `list(links, meta, data)`.
#' @export
svc_entity_list_query <- function(sort = "entity_id", filter = "", fields = "",
                                   page_after = 0, page_size = "10",
                                   fspec = "entity_id,symbol,disease_ontology_name,hpo_mode_of_inheritance_term_name,category,ndd_phenotype_word,details", # nolint: line_length_linter
                                   compact = "false", pool,
                                   api_base_url = if (exists("dw")) dw$api_base_url else NULL) {
  start_time <- Sys.time()

  is_compact <- svc_entity_compact_flag(compact)

  # Derive allowlist from ndd_entity_view; returns NULL on transient DB error
  # (legacy behavior: allowlist disabled, bare-identifier check still applies).
  entity_allowed_cols <- allowed_columns_for_view("ndd_entity_view")

  sort_exprs <- generate_sort_expressions(sort, unique_id = "entity_id",
    allowed_columns = entity_allowed_cols)

  # The variation terms live in a join table, not in the entity view.
  resolve_vario <- function(clause) vario_filter_expression(clause, pool)
  filter_exprs <- generate_filter_expressions(filter,
    allowed_columns = entity_allowed_cols,
    column_resolvers = list(vario_id = resolve_vario, modifier_variant_id = resolve_vario))

  ndd_entity_review <- primary_approved_reviews(pool, cols = c("entity_id", "synopsis"))

  ndd_entity_view_lazy <- pool %>%
    tbl("ndd_entity_view") %>%
    left_join(ndd_entity_review, by = c("entity_id"))

  sort_rows <- function(rows) apply_sort_expressions(rows, sort_exprs)

  # A search over all columns makes MySQL compute every column of the view for
  # every row, which takes longer than fetching the rows.
  searches_all_columns <- grepl("everything()", filter_exprs, fixed = TRUE)

  if (is_compact && nzchar(filter_exprs)) {
    # Fast path: only the matching rows are fetched, so they also have to serve
    # as the source of the column specs.
    matching_entities <- if (searches_all_columns) {
      ndd_entity_view_lazy %>%
        collect() %>%
        apply_filter_expressions(filter_exprs)
    } else {
      collect_with_filter_pushdown(ndd_entity_view_lazy, filter_exprs, "entity-list")
    }
    sysndd_db_disease_table <- sort_rows(matching_entities)
    ndd_entity_view <- sysndd_db_disease_table
    cursor_source <- ndd_entity_view_lazy
  } else {
    # ndd_entity_view stays global: the column specs are built from it, and an
    # empty all() match must not empty the table header (#709).
    ndd_entity_view <- ndd_entity_view_lazy %>% collect()
    sysndd_db_disease_table <- ndd_entity_view %>%
      apply_filter_expressions(filter_exprs) %>%
      sort_rows()
    cursor_source <- ndd_entity_view
  }

  page_after <- resolve_page_after(
    sysndd_db_disease_table, page_after, "entity_id", cursor_source, sort_rows, page_size
  )

  result <- svc_entity_shape_entity_page(
    sysndd_db_disease_table = sysndd_db_disease_table,
    ndd_entity_view = ndd_entity_view,
    sort = sort, filter = filter, fields = fields,
    page_after = page_after, page_size = page_size,
    fspec = fspec, is_compact = is_compact,
    api_base_url = api_base_url
  )

  end_time <- Sys.time()
  result$meta$executionTime <- as.character(
    paste0(round(end_time - start_time, 2), " secs")
  )

  result
}


#' The entity id as a one-row tibble if the public entity view lists it
#'
#' Zero rows for an inactive or unknown entity, so a join against this returns
#' nothing for it.
#'
#' @param sysndd_id Entity id.
#' @param pool Database connection pool.
#' @return Tibble with the single column entity_id.
#' @export
svc_entity_visible_id <- function(sysndd_id, pool) {
  pool %>%
    tbl("ndd_entity_view") %>%
    dplyr::filter(entity_id == sysndd_id) %>%
    dplyr::select(entity_id) %>%
    dplyr::collect()
}


#' `GET /entity/<id>/phenotypes` — DB-touching orchestrator
#'
#' @param sysndd_id Entity id.
#' @param current_review Logical (or plumber-coerced equivalent); TRUE reads
#'   the currently active review only, FALSE reads all approved-primary
#'   reviews (legacy "all reviews" mode).
#' @param approved_review_ids Pre-fetched approved-primary review ids for the
#'   `current_review = FALSE` branch (ignored when `current_review` is TRUE);
#'   the caller computes this via `primary_approved_reviews()` so the
#'   approved-review gate stays visible at the endpoint layer.
#' @param pool Database connection pool.
#' @return Tibble of entity_id, phenotype_id, HPO_term, modifier_id.
#' @export
svc_entity_phenotypes <- function(sysndd_id, current_review, approved_review_ids, pool) {
  if (current_review) {
    ndd_entity_review_list <- primary_approved_reviews(pool) %>%
      dplyr::filter(entity_id == sysndd_id) %>%
      dplyr::select(entity_id, review_id, synopsis, review_date, comment) %>%
      dplyr::arrange(review_date) %>%
      dplyr::collect()

    ndd_review_phenotype_conn_coll <- pool %>%
      tbl("ndd_review_phenotype_connect") %>%
      dplyr::filter(review_id %in% ndd_entity_review_list$review_id & is_active == 1) %>%
      collect()
  } else {
    ndd_review_phenotype_conn_coll <- pool %>%
      tbl("ndd_review_phenotype_connect") %>%
      dplyr::filter(is_active == 1 & entity_id == sysndd_id & review_id %in% approved_review_ids) %>%
      collect()
  }

  phenotype_list_collected <- pool %>%
    tbl("phenotype_list") %>%
    collect()

  svc_entity_visible_id(sysndd_id, pool) %>%
    inner_join(ndd_review_phenotype_conn_coll, by = c("entity_id")) %>%
    inner_join(phenotype_list_collected, by = c("phenotype_id")) %>%
    dplyr::select(entity_id, phenotype_id, HPO_term, modifier_id) %>%
    arrange(phenotype_id) %>%
    unique()
}


#' `GET /entity/<id>/variation` — DB-touching orchestrator
#'
#' Each returned term carries a `provenance` list-column (#608): NULL — i.e.
#' JSON `null` — when the term has no assertion row, which the API contract
#' defines as curator-authored, and otherwise the compact
#' `state`/`max_strength`/`sources` block built by
#' `svc_variation_attach_provenance()`
#' (services/entity-variation-provenance-service.R). Provenance costs exactly
#' ONE extra query per request (`provenance_for_entity()`) followed by a pure
#' in-memory join — never one query per term — and the route stays DB-only.
#' With zero assertion rows the response is inert: `provenance` is null on
#' every term and no other field changes (the release gate, spec 7.1; locked by
#' tests/testthat/test-unit-variation-provenance-endpoints.R).
#'
#' @inheritParams svc_entity_phenotypes
#' @return Tibble of entity_id, vario_id, vario_name, modifier_id, provenance.
#' @export
svc_entity_variation <- function(sysndd_id, current_review, approved_review_ids, pool) {
  if (current_review) {
    ndd_entity_review_list <- primary_approved_reviews(pool) %>%
      dplyr::filter(entity_id == sysndd_id) %>%
      dplyr::select(entity_id, review_id, synopsis, review_date, comment) %>%
      dplyr::arrange(review_date) %>%
      dplyr::collect()

    ndd_review_variation_conn_coll <- pool %>%
      tbl("ndd_review_variation_ontology_connect") %>%
      dplyr::filter(review_id %in% ndd_entity_review_list$review_id
        & entity_id == sysndd_id & is_active == 1) %>%
      collect()
  } else {
    ndd_review_variation_conn_coll <- pool %>%
      tbl("ndd_review_variation_ontology_connect") %>%
      dplyr::filter(is_active == 1 & entity_id == sysndd_id & review_id %in% approved_review_ids) %>%
      collect()
  }

  variation_list_collected <- pool %>%
    tbl("variation_ontology_list") %>%
    collect()

  variation_terms <- ndd_review_variation_conn_coll %>%
    inner_join(variation_list_collected, by = c("vario_id")) %>%
    dplyr::select(entity_id, vario_id, vario_name, modifier_id) %>%
    arrange(vario_id) %>%
    unique()

  # Provenance is attached AFTER unique(): a list-column would break unique().
  # One query, then a pure join on the full (entity_id, vario_id, modifier_id)
  # identity — `present` and `absent` are different claims and get independent
  # provenance. Deliberately NOT tryCatch-wrapped: a swallowed failure here
  # would render every term as curator-authored, which is the exact
  # fabrication this feature exists to prevent (see the module header of
  # services/entity-variation-provenance-service.R).
  svc_variation_attach_provenance(
    variation_terms,
    provenance_for_entity(pool, sysndd_id)
  )
}


#' `GET /entity/<id>/review` — DB-touching orchestrator
#'
#' @param sysndd_id Entity id.
#' @param pool Database connection pool.
#' @return Single-row-per-entity tibble of entity_id, review_id, synopsis,
#'   review_date, comment (NA columns when there is no approved-primary
#'   review).
#' @export
svc_entity_review <- function(sysndd_id, pool) {
  ndd_entity_review_list <- primary_approved_reviews(pool) %>%
    dplyr::filter(entity_id == sysndd_id) %>%
    dplyr::select(entity_id, review_id, synopsis, review_date, comment) %>%
    dplyr::arrange(review_date) %>%
    dplyr::collect()

  tibble::as_tibble(sysndd_id) %>%
    dplyr::select(entity_id = value) %>%
    mutate(entity_id = as.integer(entity_id)) %>%
    left_join(ndd_entity_review_list, by = c("entity_id"))
}


#' `GET /entity/<id>/status` — DB-touching orchestrator
#'
#' @param sysndd_id Entity id.
#' @param pool Database connection pool.
#' @return Tibble of status_id, entity_id, category, category_id, status_date,
#'   comment, problematic for the entity's active + approved status rows.
#' @export
svc_entity_status <- function(sysndd_id, pool) {
  ndd_entity_status_collected <- pool %>%
    tbl("ndd_entity_status") %>%
    dplyr::filter(entity_id == sysndd_id & is_active == 1 & status_approved == 1) %>%
    collect()

  entity_status_categories_coll <- pool %>%
    tbl("ndd_entity_status_categories_list") %>%
    collect()

  ndd_entity_status_collected %>%
    inner_join(entity_status_categories_coll, by = c("category_id")) %>%
    dplyr::select(
      status_id,
      entity_id,
      category,
      category_id,
      status_date,
      comment,
      problematic
    ) %>%
    arrange(status_date)
}


#' `GET /entity/<id>/publications` — DB-touching orchestrator
#'
#' @inheritParams svc_entity_phenotypes
#' @return Tibble of entity_id, publication_id, publication_type, is_reviewed.
#' @export
svc_entity_publications <- function(sysndd_id, current_review, approved_review_ids, pool) {
  if (current_review) {
    ndd_entity_review_list <- primary_approved_reviews(pool) %>%
      dplyr::filter(entity_id == sysndd_id) %>%
      dplyr::select(entity_id, review_id, synopsis, review_date, comment) %>%
      dplyr::arrange(review_date) %>%
      dplyr::collect()

    review_publication_join_coll <- pool %>%
      tbl("ndd_review_publication_join") %>%
      dplyr::filter(review_id %in% ndd_entity_review_list$review_id) %>%
      collect()
  } else {
    review_publication_join_coll <- pool %>%
      tbl("ndd_review_publication_join") %>%
      dplyr::filter(is_reviewed == 1 & entity_id == sysndd_id & review_id %in% approved_review_ids) %>%
      collect()
  }

  # Inner join: an entity without publications yields no rows. A left join
  # would yield one row of NA, which reads as a publication.
  svc_entity_visible_id(sysndd_id, pool) %>%
    inner_join(review_publication_join_coll, by = c("entity_id")) %>%
    dplyr::select(entity_id, publication_id, publication_type, is_reviewed) %>%
    arrange(publication_id) %>%
    unique()
}
