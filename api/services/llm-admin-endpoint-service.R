# services/llm-admin-endpoint-service.R
#
# Service layer for the Administrator-only LLM admin surface (config, cache,
# regeneration, logs, validation, prompts). Extracted from
# endpoints/llm_admin_endpoints.R (issue #346) to keep the endpoint file a
# thin decorator/role-gate shell. Each function wraps the already-loaded
# functions/llm-*.R repository/config layer (get_cache_statistics(),
# get_cached_summaries_paginated(), clear_llm_cache(), llm_model_config_*(),
# llm_regenerate_load_clusters(), etc.) — no new SQL, no new Gemini calls.
#
# Response shape: a function that can return a non-200 status returns
# `list(http_status = <int>, body = <list>)` (see `.svc_llm_admin_result()`);
# the endpoint sets `res$status <- outcome$http_status` and returns
# `outcome$body` unchanged, so JSON output is byte-identical to the
# pre-refactor inline handler. Always-200 functions return the body directly.
#
# `svc_llm_admin_*` prefix avoids shadowing repository/service functions in
# the global environment (AGENTS.md service-prefix invariant).

#' Build a `list(http_status, body)` envelope.
#' @keywords internal
.svc_llm_admin_result <- function(http_status, ...) {
  list(http_status = http_status, body = list(...))
}

## -------------------------------------------------------------------##
## Shared helpers
## -------------------------------------------------------------------##

#' Resolve the runtime config list used for Gemini model resolution.
#'
#' base:: namespacing is required: the live runtime attaches packages (e.g.
#' via biomaRt/AnnotationDbi) that mask base `exists`/`get` with S4 generics
#' that reject the `inherits=` argument, which otherwise 500s this endpoint.
#'
#' @return The `dw` config list from .GlobalEnv, or NULL when absent.
#' @export
svc_llm_admin_runtime_config <- function() {
  if (base::exists("dw", envir = .GlobalEnv, inherits = FALSE)) {
    return(base::get("dw", envir = .GlobalEnv, inherits = FALSE))
  }
  NULL
}

## -------------------------------------------------------------------##
## LLM Configuration
## -------------------------------------------------------------------##

#' Build the GET /config response body.
#' @export
svc_llm_admin_get_config <- function() {
  runtime_config <- svc_llm_admin_runtime_config()
  resolved <- llm_model_config_resolve(config = runtime_config)

  available_models <- lapply(list_gemini_models(), function(name) {
    info <- get_gemini_model_metadata(name)
    list(
      model_id = name,
      display_name = info$display_name,
      description = info$description,
      rpm_limit = info$rpm_limit,
      rpd_limit = info$rpd_limit,
      recommended_for = info$recommended_for,
      status = info$status,
      allowed = info$allowed
    )
  })

  list(
    gemini_configured = is_gemini_configured(),
    current_model = resolved$model,
    source = resolved$source,
    default_model = resolved$default_model,
    # The stored selection; NA (JSON null) when the environment or config decides.
    # A NULL would become {} in the response.
    selected_model = resolved$admin_model %||% NA_character_,
    valid = resolved$valid,
    operator_allowed = resolved$operator_allowed,
    warning = resolved$warning,
    available_models = available_models,
    rate_limit = GEMINI_RATE_LIMIT
  )
}

#' Validate + store a PUT /config model change.
#'
#' The choice is stored in the database, so it reaches the workers that generate
#' the summaries and survives a restart.
#'
#' @param model Character Gemini model id requested by the admin.
#' @param user_id Integer id of the admin, or NULL.
#' @return `list(http_status, body)`. 400 on an invalid model.
#' @export
svc_llm_admin_update_config <- function(model, user_id = NULL) {
  runtime_config <- svc_llm_admin_runtime_config()
  validation <- llm_model_config_validate(model, config = runtime_config)
  if (!isTRUE(validation$valid)) {
    return(.svc_llm_admin_result(
      400,
      error = "INVALID_MODEL",
      error_code = validation$error_code,
      message = validation$message,
      available_models = list_gemini_models()
    ))
  }

  llm_setting_set("gemini_model", model, updated_by = user_id)
  logger::log_info("LLM model changed to: {model}")

  .svc_llm_admin_result(
    200,
    success = TRUE,
    message = paste("Model changed to", model),
    model = model
  )
}

#' Remove the stored model, so GEMINI_MODEL, the config file or the built-in
#' default decides again.
#'
#' @return The model that applies now, in the shape of the PUT response.
#' @export
svc_llm_admin_reset_config <- function() {
  llm_setting_delete("gemini_model")
  resolved <- llm_model_config_resolve(config = svc_llm_admin_runtime_config())
  logger::log_info("LLM model selection removed, now using: {resolved$model}")
  list(
    success = TRUE,
    message = paste0("Model reset to ", resolved$model, " (", resolved$source, ")"),
    model = resolved$model,
    source = resolved$source
  )
}

## -------------------------------------------------------------------##
## LLM Cache
## -------------------------------------------------------------------##

#' Build the GET /cache/stats response body.
#' @export
svc_llm_admin_cache_stats <- function() {
  get_cache_statistics()
}

#' Coerce a query param to a length-1 integer, normalizing an omitted (NULL)
#' or otherwise non-scalar value to `NA_integer_`.
#'
#' `as.integer(NULL)` is a length-0 `integer(0)`, which would poison the
#' downstream `is.na(x) || x < 1L` short-circuit (`||` on a length-0 operand
#' errors, 500ing the endpoint before the limit/offset fallback runs, #532).
#' Mapping any non-length-1 result to `NA_integer_` lets the existing is.na()
#' fallback logic treat an omitted page/per_page identically to a blank "".
#' @keywords internal
.svc_llm_admin_coerce_int <- function(x) {
  v <- suppressWarnings(as.integer(x))
  if (length(v) != 1L) NA_integer_ else v
}

#' Resolve the legacy page/per_page pagination contract (D5 limit/offset
#' aliases). Shared by the cache-summaries and generation-logs listings.
#' @keywords internal
.svc_llm_admin_resolve_pagination <- function(page, per_page, limit, offset) {
  page_val     <- .svc_llm_admin_coerce_int(page)
  per_page_val <- .svc_llm_admin_coerce_int(per_page)
  limit_val    <- .svc_llm_admin_coerce_int(limit)
  offset_val   <- .svc_llm_admin_coerce_int(offset)

  if (is.na(per_page_val) || per_page_val < 1L) {
    per_page_val <- if (!is.na(limit_val) && limit_val >= 1L) min(limit_val, 500L) else 50L
  } else {
    per_page_val <- min(per_page_val, 500L)
  }
  if (is.na(page_val) || page_val < 1L) {
    page_val <- if (!is.na(offset_val) && offset_val >= 0L) {
      floor(offset_val / max(per_page_val, 1L)) + 1L
    } else {
      1L
    }
  }
  list(page = page_val, per_page = per_page_val)
}

#' Derive the legacy `total` field from a repository pagination result.
#' @keywords internal
.svc_llm_admin_total_from_result <- function(result) {
  if (!is.null(result$total)) {
    result$total
  } else if (is.data.frame(result$data)) {
    nrow(result$data)
  } else {
    length(result$data)
  }
}

#' Build the GET /cache/summaries response body (paginated).
#'
#' Preserves the legacy `{data, total, page, per_page}` envelope expected by
#' `useLlmAdmin.ts` / `types/llm.ts::PaginatedCacheSummaries`.
#' @export
svc_llm_admin_cache_summaries <- function(cluster_type = NULL, validation_status = NULL,
                                           page = NULL, per_page = NULL,
                                           limit = NULL, offset = NULL) {
  resolved <- .svc_llm_admin_resolve_pagination(page, per_page, limit, offset)

  if (!is.null(cluster_type) && cluster_type == "") cluster_type <- NULL
  if (!is.null(validation_status) && validation_status == "") validation_status <- NULL

  result <- get_cached_summaries_paginated(
    cluster_type = cluster_type,
    validation_status = validation_status,
    page = resolved$page,
    per_page = resolved$per_page
  )

  list(
    data     = result$data,
    total    = .svc_llm_admin_total_from_result(result),
    page     = resolved$page,
    per_page = resolved$per_page
  )
}

#' Validate + apply a DELETE /cache request.
#'
#' @param cluster_type One of "all", "functional", "phenotype".
#' @return `list(http_status, body)`. 400 on an invalid cluster_type.
#' @export
svc_llm_admin_clear_cache <- function(cluster_type = "all") {
  valid_types <- c("all", "functional", "phenotype")
  if (!cluster_type %in% valid_types) {
    return(.svc_llm_admin_result(
      400,
      error = "INVALID_CLUSTER_TYPE",
      message = paste("Invalid cluster_type. Valid options:", paste(valid_types, collapse = ", "))
    ))
  }

  result <- clear_llm_cache(cluster_type)
  .svc_llm_admin_result(
    200,
    success = TRUE,
    message = paste("Cache cleared:", result$count, "entries deleted"),
    cleared_count = result$count
  )
}

## -------------------------------------------------------------------##
## LLM Regeneration (snapshot-driven, #488)
## -------------------------------------------------------------------##

#' Trigger snapshot-driven LLM batch regeneration for one or more cluster
#' types.
#'
#' Never recomputes clustering: each cluster type is driven from the
#' PUBLISHED analysis snapshot, so generated summaries' hashes match what
#' serving looks up. Every requested snapshot is checked before anything is
#' queued: a cluster type without a public-ready snapshot fails the whole
#' request with 409.
#'
#' @param load_clusters Injectable; [llm_regenerate_load_clusters()].
#' @param trigger Injectable; [trigger_llm_batch_generation()].
#' @return 503 if Gemini is not configured, 400 on an invalid cluster_type,
#'   409 when a snapshot is not ready, 202 when at least one job is active, 200
#'   with status "skipped" when none could be queued. `results` holds the
#'   outcome per cluster type; `job_id` and `status_url` name its first job.
#' @export
svc_llm_admin_regenerate <- function(cluster_type = "all", force = FALSE,
                                      load_clusters = llm_regenerate_load_clusters,
                                      trigger = trigger_llm_batch_generation) {
  if (!is_gemini_configured()) {
    return(.svc_llm_admin_result(
      503,
      error = "GEMINI_NOT_CONFIGURED",
      message = "GEMINI_API_KEY environment variable is not set. LLM features are disabled."
    ))
  }

  valid_types <- c("all", "functional", "phenotype")
  if (!cluster_type %in% valid_types) {
    return(.svc_llm_admin_result(
      400,
      error = "INVALID_CLUSTER_TYPE",
      message = paste("Invalid cluster_type. Valid options:", paste(valid_types, collapse = ", "))
    ))
  }

  # Coerce force robustly (Plumber query params arrive as strings; NA -> FALSE).
  force <- isTRUE(suppressWarnings(as.logical(force)))

  cluster_types_to_process <- if (cluster_type == "all") {
    c("functional", "phenotype")
  } else {
    cluster_type
  }

  loaded <- lapply(cluster_types_to_process, load_clusters)
  for (snapshot in loaded) {
    if (!isTRUE(snapshot$ready)) {
      return(.svc_llm_admin_result(
        409,
        error = "SNAPSHOT_NOT_READY",
        message = paste0(
          "No public-ready analysis snapshot is available for '", snapshot$cluster_type,
          "' clusters. Refresh the analysis snapshot (POST /api/admin/analysis/snapshots/refresh) ",
          "before regenerating summaries."
        ),
        cluster_type = snapshot$cluster_type,
        reason = snapshot$reason %||% "snapshot_not_ready"
      ))
    }
  }

  parent_job_id <- uuid::UUIDgenerate()
  results <- lapply(loaded, function(snapshot) {
    result <- trigger(
      snapshot$clusters,
      cluster_type = snapshot$cluster_type,
      parent_job_id = parent_job_id,
      force = force
    )
    if (!is.null(result$job_id)) {
      result$status_url <- paste0("/api/jobs/", result$job_id, "/status")
    }
    result
  })
  names(results) <- cluster_types_to_process

  jobs <- Filter(function(result) !is.null(result$job_id), results)
  if (length(jobs) == 0L) {
    return(.svc_llm_admin_result(
      200,
      status = "skipped",
      cluster_types = cluster_types_to_process,
      force = force,
      results = results
    ))
  }

  .svc_llm_admin_result(
    202,
    job_id = jobs[[1]]$job_id,
    status = "accepted",
    status_url = jobs[[1]]$status_url,
    cluster_types = cluster_types_to_process,
    force = force,
    results = results
  )
}

## -------------------------------------------------------------------##
## LLM Logs
## -------------------------------------------------------------------##

#' Build the GET /logs response body (paginated).
#'
#' Preserves the legacy `{data, total, page, per_page}` envelope expected by
#' `useLlmAdmin.ts` / `types/llm.ts::PaginatedLogs`.
#' @export
svc_llm_admin_generation_logs <- function(cluster_type = NULL, status = NULL,
                                           from_date = NULL, to_date = NULL,
                                           page = NULL, per_page = NULL,
                                           limit = NULL, offset = NULL) {
  resolved <- .svc_llm_admin_resolve_pagination(page, per_page, limit, offset)

  if (!is.null(cluster_type) && cluster_type == "") cluster_type <- NULL
  if (!is.null(status) && status == "") status <- NULL
  if (!is.null(from_date) && from_date == "") from_date <- NULL
  if (!is.null(to_date) && to_date == "") to_date <- NULL

  result <- get_generation_logs_paginated(
    cluster_type = cluster_type,
    status = status,
    from_date = from_date,
    to_date = to_date,
    page = resolved$page,
    per_page = resolved$per_page
  )

  list(
    data     = result$data,
    total    = .svc_llm_admin_total_from_result(result),
    page     = resolved$page,
    per_page = resolved$per_page
  )
}

## -------------------------------------------------------------------##
## LLM Validation
## -------------------------------------------------------------------##

#' Validate or reject a cached summary (manual admin override).
#'
#' Validating a proposed replacement publishes it and retires the summary that
#' was published before.
#'
#' @param user_id Requesting admin's user id (attribution; may be NULL).
#' @return 400 on an invalid action, 404 for an unknown cache entry, 409 for one
#'   that was replaced by a newer entry, 200 with the new validation_status
#'   otherwise.
#' @export
svc_llm_admin_validate_cache <- function(cache_id, action, user_id = NULL) {
  valid_actions <- c("validate", "reject")
  if (!action %in% valid_actions) {
    return(.svc_llm_admin_result(
      400,
      error = "INVALID_ACTION",
      message = paste("Invalid action. Valid options:", paste(valid_actions, collapse = ", "))
    ))
  }

  new_status <- if (action == "validate") "validated" else "rejected"
  outcome <- update_validation_status(
    cache_id = suppressWarnings(as.integer(cache_id)),
    validation_status = new_status,
    validated_by = user_id
  )

  if (outcome == "superseded") {
    return(.svc_llm_admin_result(
      409,
      error = "CACHE_ENTRY_SUPERSEDED",
      message = paste0(
        "Cache entry '", cache_id, "' was replaced by a newer summary and can no longer be changed"
      )
    ))
  }
  if (outcome != "updated") {
    return(.svc_llm_admin_result(
      404,
      error = "CACHE_ENTRY_NOT_FOUND",
      message = paste0("Cache entry '", cache_id, "' does not exist")
    ))
  }

  .svc_llm_admin_result(
    200,
    success = TRUE,
    message = paste("Cache entry", new_status),
    cache_id = as.integer(cache_id),
    validation_status = new_status
  )
}

## -------------------------------------------------------------------##
## LLM Prompts
## -------------------------------------------------------------------##

#' Build the GET /prompts response body.
#' @export
svc_llm_admin_get_prompts <- function() {
  llm_prompt_examples()
}
