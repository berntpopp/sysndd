# functions/llm-regenerate-helpers.R
#
# Snapshot-driven LLM cluster-summary regeneration (#488).
#
# The admin `POST /api/llm/regenerate` endpoint used to recompute clustering
# INLINE (functional `gen_string_clust_obj_mem`; phenotype rebuilt MCA/HCPC +
# `gen_mca_clust_obj_mem`) independently of the analysis-snapshot builder. That
# independent recompute produced DIFFERENT `cluster_hash` values than the
# published snapshot, so the generated summaries could never be served (serving
# looks them up by the snapshot's stored `cluster_hash`), and because each write
# flips `is_current`, a forced regeneration actively un-matched the previously
# correct summaries -> every cluster fell back to "being prepared".
#
# This module drives regeneration from the PUBLISHED snapshot's stored clusters
# instead, so the summaries' hashes match what serving looks up by construction.
# `service_analysis_snapshot_shape_clusters()` re-expands the stored clusters
# into the exact tibble shape `llm_batch_executor` consumes (`cluster`,
# `hash_filter` == stored cluster_hash, `identifiers`, and the phenotype
# metadata list-cols `quali_inp_var` / `quali_sup_var` / `quanti_sup_var`).
#
# The snapshot fetch / shaping / trigger dependencies are injectable so the
# orchestration is unit-testable without a database.

if (!exists("%||%", mode = "function")) {
  `%||%` <- function(x, y) if (is.null(x)) y else x
}

#' Map an LLM cluster_type to its analysis-snapshot coordinates.
#'
#' @param cluster_type "functional" or "phenotype".
#' @return list(analysis_type, cluster_kind, params) or NULL for an unknown type.
#' @export
llm_regenerate_cluster_type_map <- function(cluster_type) {
  switch(as.character(cluster_type[[1]]),
    functional = list(
      analysis_type = "functional_clusters",
      cluster_kind = "functional",
      params = list(algorithm = "leiden")
    ),
    phenotype = list(
      analysis_type = "phenotype_clusters",
      cluster_kind = "phenotype",
      params = list()
    ),
    NULL
  )
}

#' Resolve the public-ready snapshot for a cluster type.
#'
#' Wraps `analysis_snapshot_get_public()`, which takes a PARAMETER HASH rather
#' than a params list, so the caller's `params` are normalized first.
#'
#' @keywords internal
llm_regenerate_default_snapshot_loader <- function(analysis_type, params = list(), conn = NULL) {
  normalized <- analysis_snapshot_normalize_params(analysis_type, params)
  analysis_snapshot_get_public(
    normalized$analysis_type,
    normalized$parameter_hash,
    conn = conn
  )
}

#' Load the clusters of the published snapshot in the batch generator's shape.
#'
#' Never recomputes clustering and changes nothing, so a caller can check every
#' requested cluster type before it queues work for any of them.
#'
#' @param cluster_type "functional" or "phenotype".
#' @param get_snapshot Injected snapshot fetcher (default the MCP repo reader).
#' @param shape_clusters Injected snapshot->clusters shaper.
#' @return list(ready, cluster_type, ...): when ready, includes `clusters`; when
#'   not ready, a `reason` (the caller should surface a 409, not recompute).
#' @export
llm_regenerate_load_clusters <- function(cluster_type,
                                         get_snapshot = llm_regenerate_default_snapshot_loader,
                                         shape_clusters = service_analysis_snapshot_shape_clusters) {
  map <- llm_regenerate_cluster_type_map(cluster_type)
  not_ready <- function(reason) {
    list(
      ready = FALSE,
      reason = reason,
      cluster_type = as.character(cluster_type),
      analysis_type = map$analysis_type
    )
  }
  if (is.null(map)) {
    return(not_ready("unsupported_cluster_type"))
  }

  snap <- get_snapshot(map$analysis_type, map$params)
  # The loader returns list(manifest=, status_code=, clusters=, cluster_members=).
  # It has NO `$snapshot` key -- testing for one made this endpoint return 409
  # SNAPSHOT_NOT_READY for every cluster type on a fully healthy snapshot, and
  # the unit fakes hid it by inventing that shape.
  if (is.null(snap) || !identical(snap$status_code %||% NA_character_, "available")) {
    return(not_ready("snapshot_not_ready"))
  }

  clusters <- shape_clusters(snap, cluster_kind = map$cluster_kind)
  if (is.null(clusters) || !is.data.frame(clusters) || nrow(clusters) == 0L) {
    return(not_ready("snapshot_empty"))
  }

  list(
    ready = TRUE,
    cluster_type = cluster_type,
    analysis_type = map$analysis_type,
    clusters = clusters
  )
}
