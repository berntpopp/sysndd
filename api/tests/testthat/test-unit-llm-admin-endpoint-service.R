# tests/testthat/test-unit-llm-admin-endpoint-service.R
#
# Host-runnable unit tests for the Administrator-only LLM admin endpoint
# service (services/llm-admin-endpoint-service.R, issue #346). Every external
# dependency (functions/llm-*.R repository/config layer) is mocked, so these
# tests need no RMariaDB / live database and no ellmer/Gemini SDK. They cover:
#   - GET /config model resolution + available_models/rate_limit shape
#   - PUT /config model validation (400) and storing the choice
#   - GET /cache/stats delegation
#   - GET /cache/summaries + GET /logs: the legacy page/per_page/limit/offset
#     pagination contract and "" -> NULL filter coercion
#   - DELETE /cache: cluster_type validation (400) and cleared_count shape
#   - POST /regenerate: Gemini-not-configured (503), invalid cluster_type
#     (400), snapshot-not-ready (409, nothing queued for any cluster type),
#     force coercion + forwarding, and the 202 Accepted envelope — all driven
#     through the injectable `load_clusters` / `trigger` dependencies, so
#     clustering is never recomputed inline (#488)
#   - POST /cache/<id>/validate: action validation, unknown entry (404), and
#     attribution from the caller's user_id
#   - GET /prompts delegation

library(testthat)
library(tibble)

# ---------------------------------------------------------------------------
# Test harness: build a fresh, isolated environment with baseline stubs for
# every external dependency the service calls (the functions/llm-*.R
# repository/config layer), then source ONLY the service file into it. This
# mirrors test-unit-llm-regenerate.R's source_batch_generator_env(): it
# exercises the REAL service logic end-to-end against controllable mocks
# without sourcing functions/llm-types.R / llm-judge.R (top-level
# ellmer::type_object() calls that error when ellmer is not installed) or
# functions/db-helpers.R (library(RMariaDB), not installed on host).
# ---------------------------------------------------------------------------

build_llm_admin_service_env <- function() {
  env <- new.env(parent = globalenv())
  env$`%||%` <- function(a, b) if (is.null(a)) b else a

  # --- functions/llm-model-config.R ---
  env$llm_model_config_resolve <- function(config = NULL) {
    list(
      model = "gemini-3.5-flash", source = "default",
      default_model = "gemini-3.5-flash", valid = TRUE,
      operator_allowed = FALSE, warning = NA_character_
    )
  }
  env$llm_model_config_validate <- function(model, config = NULL) {
    list(valid = TRUE, error_code = NA_character_, message = NA_character_)
  }
  env$list_gemini_models <- function(...) c("gemini-3.5-flash", "gemini-2.5-flash")
  env$get_gemini_model_metadata <- function(model_id) {
    list(
      display_name = model_id, description = "desc", rpm_limit = 30L,
      rpd_limit = 1000L, recommended_for = "general", status = "stable",
      allowed = TRUE
    )
  }
  env$is_gemini_configured <- function() TRUE
  env$GEMINI_RATE_LIMIT <- list(
    capacity = 30, fill_time_s = 60, backoff_base = 2, max_retries = 3
  )

  # --- functions/llm-cache-admin-repository.R ---
  env$get_cache_statistics <- function() list(total_entries = 0L)
  env$get_cached_summaries_paginated <- function(cluster_type = NULL, validation_status = NULL,
                                                  page = 1L, per_page = 20L) {
    list(data = tibble::tibble(), total = 0L, page = page, per_page = per_page)
  }
  env$clear_llm_cache <- function(cluster_type = "all") list(count = 0L)
  env$get_generation_logs_paginated <- function(cluster_type = NULL, status = NULL,
                                                 from_date = NULL, to_date = NULL,
                                                 page = 1L, per_page = 50L) {
    list(data = tibble::tibble(), total = 0L, page = page, per_page = per_page)
  }

  # --- functions/llm-cache-repository.R ---
  env$update_validation_status <- function(cache_id, validation_status, validated_by = NULL) "updated"

  # --- functions/llm-settings-repository.R, llm-prompt-examples.R ---
  env$llm_setting_set <- function(key, value, updated_by = NULL) invisible(NULL)
  env$llm_setting_delete <- function(key) invisible(NULL)
  env$llm_prompt_examples <- function() list(functional_generation = list(version = "1.0"))

  # --- functions/llm-regenerate-helpers.R, llm-batch-generator.R ---
  env$llm_regenerate_load_clusters <- function(...) stop("not stubbed")
  env$trigger_llm_batch_generation <- function(...) stop("not stubbed")

  source_api_file("services/llm-admin-endpoint-service.R", local = FALSE, envir = env)
  env
}

# Temporarily override bindings directly in `env`, run `code`, then restore.
with_env_mocks <- function(env, mocks, code) {
  originals <- list()
  had_prev <- list()
  for (name in names(mocks)) {
    had_prev[[name]] <- exists(name, envir = env, inherits = FALSE)
    if (had_prev[[name]]) originals[[name]] <- get(name, envir = env, inherits = FALSE)
    assign(name, mocks[[name]], envir = env)
  }
  on.exit({
    for (name in names(mocks)) {
      if (isTRUE(had_prev[[name]])) {
        assign(name, originals[[name]], envir = env)
      } else if (exists(name, envir = env, inherits = FALSE)) {
        rm(list = name, envir = env)
      }
    }
  }, add = TRUE)
  force(code)
}

# =============================================================================
# Shared helper: svc_llm_admin_runtime_config()
# =============================================================================

test_that("runtime_config returns NULL when no `dw` global exists", {
  env <- build_llm_admin_service_env()
  if (exists("dw", envir = .GlobalEnv, inherits = FALSE)) rm("dw", envir = .GlobalEnv)
  expect_null(env$svc_llm_admin_runtime_config())
})

test_that("runtime_config returns the `dw` global when present", {
  env <- build_llm_admin_service_env()
  assign("dw", list(gemini_model = "gemini-2.5-flash"), envir = .GlobalEnv)
  on.exit(rm("dw", envir = .GlobalEnv), add = TRUE)
  expect_equal(env$svc_llm_admin_runtime_config()$gemini_model, "gemini-2.5-flash")
})

# =============================================================================
# GET /config, PUT /config
# =============================================================================

test_that("get_config returns resolved model, available_models, and rate_limit", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_get_config()

  expect_true(result$gemini_configured)
  expect_equal(result$current_model, "gemini-3.5-flash")
  expect_length(result$available_models, 2)
  expect_equal(result$available_models[[1]]$model_id, "gemini-3.5-flash")
  expect_equal(result$rate_limit$capacity, 30)
  # NULL would reach the page as {} and look like a stored model.
  body <- jsonlite::toJSON(result, auto_unbox = TRUE, na = "null")
  expect_match(as.character(body), '"selected_model":null', fixed = TRUE)
})

test_that("update_config returns 400 with available_models on an invalid model", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(
    llm_model_config_validate = function(model, config = NULL) {
      list(valid = FALSE, error_code = "llm_model_invalid", message = "not allowed")
    }
  ), {
    result <- env$svc_llm_admin_update_config("bogus-model")
    expect_equal(result$http_status, 400)
    expect_equal(result$body$error, "INVALID_MODEL")
    expect_equal(result$body$error_code, "llm_model_invalid")
    expect_true("gemini-3.5-flash" %in% result$body$available_models)
  })
})

test_that("update_config stores a valid model with the admin's id", {
  env <- build_llm_admin_service_env()
  stored <- NULL
  env$llm_setting_set <- function(key, value, updated_by = NULL) {
    stored <<- list(key = key, value = value, updated_by = updated_by)
  }

  result <- env$svc_llm_admin_update_config("gemini-2.5-flash", user_id = 7L)

  expect_equal(result$http_status, 200)
  expect_true(result$body$success)
  expect_equal(result$body$model, "gemini-2.5-flash")
  expect_equal(stored, list(key = "gemini_model", value = "gemini-2.5-flash", updated_by = 7L))
})

# =============================================================================
# GET /cache/stats
# =============================================================================

test_that("cache_stats delegates to get_cache_statistics()", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(
    get_cache_statistics = function() list(total_entries = 42L, by_status = list(pending = 1L))
  ), {
    result <- env$svc_llm_admin_cache_stats()
    expect_equal(result$total_entries, 42L)
  })
})

# =============================================================================
# GET /cache/summaries, GET /logs — legacy pagination contract
# =============================================================================

# NOTE on the calls below: `.svc_llm_admin_resolve_pagination()` must tolerate
# `page`/`per_page` being OMITTED entirely (arriving NULL), not just present-
# but-blank (""). `as.integer(NULL)` yields a length-0 `integer(0)`, which
# previously poisoned the `is.na(per_page_val) || ...` / `is.na(page_val) || ...`
# short-circuit and 500'd the endpoint BEFORE the limit/offset alias fallback
# could run (#532). The resolver now normalizes any non-length-1 coercion to
# `NA_integer_`, so an omitted page/per_page falls through to the limit/offset
# alias exactly like a present-but-blank "" does. See the dedicated
# limit/offset-only regression test below.

test_that("cache_summaries treats \"\" filters as NULL with the frontend's real page=1/per_page=50 call shape", {
  env <- build_llm_admin_service_env()
  captured <- new.env()
  with_env_mocks(env, list(
    get_cached_summaries_paginated = function(cluster_type = NULL, validation_status = NULL,
                                               page = 1L, per_page = 20L) {
      captured$cluster_type <- cluster_type
      captured$validation_status <- validation_status
      list(data = tibble::tibble(x = 1:3), total = 3L, page = page, per_page = per_page)
    }
  ), {
    result <- env$svc_llm_admin_cache_summaries(
      cluster_type = "", validation_status = "", page = "1", per_page = "50"
    )
    expect_equal(result$page, 1L)
    expect_equal(result$per_page, 50L)
    expect_equal(result$total, 3L)
    expect_null(captured$cluster_type)
    expect_null(captured$validation_status)
  })
})

test_that("cache_summaries derives page/per_page from the limit/offset alias when page/per_page are blank", {
  env <- build_llm_admin_service_env()
  # page/per_page present-but-blank ("") -> length-1 NA, so the resolver falls
  # through to the limit/offset alias without hitting the length-0 crash.
  result <- env$svc_llm_admin_cache_summaries(page = "", per_page = "", limit = "10", offset = "25")
  expect_equal(result$per_page, 10L)
  # floor(25/10) + 1 = 3
  expect_equal(result$page, 3L)
})

test_that("cache_summaries page/per_page take precedence over limit/offset when both given", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_cache_summaries(page = "2", per_page = "5", limit = "999", offset = "999")
  expect_equal(result$page, 2L)
  expect_equal(result$per_page, 5L)
})

test_that("cache_summaries caps per_page at 500", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_cache_summaries(page = "1", per_page = "9999")
  expect_equal(result$per_page, 500L)
})

test_that("cache_summaries falls back to result$data length when $total is absent", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(
    get_cached_summaries_paginated = function(...) list(data = tibble::tibble(x = 1:4))
  ), {
    result <- env$svc_llm_admin_cache_summaries(page = "1", per_page = "50")
    expect_equal(result$total, 4L)
  })
})

test_that("generation_logs applies the same pagination contract and \"\" -> NULL filters", {
  env <- build_llm_admin_service_env()
  captured <- new.env()
  with_env_mocks(env, list(
    get_generation_logs_paginated = function(cluster_type = NULL, status = NULL,
                                              from_date = NULL, to_date = NULL,
                                              page = 1L, per_page = 50L) {
      captured$status <- status
      captured$from_date <- from_date
      list(data = tibble::tibble(), total = 0L, page = page, per_page = per_page)
    }
  ), {
    result <- env$svc_llm_admin_generation_logs(
      status = "", from_date = "", page = "", per_page = "", limit = "20", offset = "0"
    )
    expect_equal(result$per_page, 20L)
    expect_equal(result$page, 1L)
    expect_null(captured$status)
    expect_null(captured$from_date)
  })
})

test_that("cache_summaries/generation_logs derive pagination from limit/offset when page/per_page are OMITTED (NULL) — #532", {
  # #532: page/per_page omitted entirely arrive as NULL; `as.integer(NULL)` is
  # length-0 `integer(0)`, which used to crash `is.na(...) || ...` and 500 the
  # endpoint BEFORE the limit/offset fallback ran. The exact production repro is
  # `GET /api/llm/cache/summaries?limit=10&offset=0` (Administrator). The resolver
  # must now fall through to the limit/offset alias instead of erroring.
  env <- build_llm_admin_service_env()

  # The exact repro: ?limit=10&offset=0 with page/per_page omitted -> 200, page 1.
  s0 <- env$svc_llm_admin_cache_summaries(limit = "10", offset = "0")
  expect_equal(s0$per_page, 10L)
  expect_equal(s0$page, 1L)

  # A non-zero offset rounds DOWN to the nearest page boundary: floor(25/10)+1 = 3.
  s <- env$svc_llm_admin_cache_summaries(limit = "10", offset = "25")
  expect_equal(s$per_page, 10L)
  expect_equal(s$page, 3L)

  l <- env$svc_llm_admin_generation_logs(limit = "10", offset = "25")
  expect_equal(l$per_page, 10L)
  expect_equal(l$page, 3L)

  # With NOTHING supplied at all (every alias omitted -> NULL) the resolver still
  # returns the documented defaults instead of crashing.
  d <- env$svc_llm_admin_cache_summaries()
  expect_equal(d$page, 1L)
  expect_equal(d$per_page, 50L)
})

# =============================================================================
# DELETE /cache
# =============================================================================

test_that("clear_cache rejects an invalid cluster_type with 400", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_clear_cache("bogus")
  expect_equal(result$http_status, 400)
  expect_equal(result$body$error, "INVALID_CLUSTER_TYPE")
})

test_that("clear_cache returns 200 with the cleared_count on a valid cluster_type", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(
    clear_llm_cache = function(cluster_type = "all") list(count = 7L)
  ), {
    result <- env$svc_llm_admin_clear_cache("functional")
    expect_equal(result$http_status, 200)
    expect_true(result$body$success)
    expect_equal(result$body$cleared_count, 7L)
  })
})

# =============================================================================
# POST /regenerate — snapshot-driven (#488)
# =============================================================================

test_that("regenerate returns 503 when Gemini is not configured", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(is_gemini_configured = function() FALSE), {
    result <- env$svc_llm_admin_regenerate(
      load_clusters = function(...) stop("must not be called")
    )
    expect_equal(result$http_status, 503)
    expect_equal(result$body$error, "GEMINI_NOT_CONFIGURED")
  })
})

test_that("regenerate returns 400 for an invalid cluster_type", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_regenerate(
    cluster_type = "nonsense",
    load_clusters = function(...) stop("must not be called")
  )
  expect_equal(result$http_status, 400)
  expect_equal(result$body$error, "INVALID_CLUSTER_TYPE")
})

ready_clusters <- function(cluster_type) {
  list(ready = TRUE, cluster_type = cluster_type, clusters = tibble::tibble(cluster = 1L))
}

test_that("regenerate queues nothing when any requested snapshot is missing", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_regenerate(
    cluster_type = "all",
    load_clusters = function(cluster_type) {
      if (cluster_type == "functional") {
        return(ready_clusters(cluster_type))
      }
      list(ready = FALSE, reason = "snapshot_not_ready", cluster_type = cluster_type)
    },
    trigger = function(...) stop("must not queue")
  )

  expect_equal(result$http_status, 409)
  expect_equal(result$body$error, "SNAPSHOT_NOT_READY")
  expect_equal(result$body$cluster_type, "phenotype")
})

test_that("regenerate forwards force and names a real job", {
  env <- build_llm_admin_service_env()
  captured <- list()
  trigger <- function(clusters, cluster_type, parent_job_id, force = FALSE) {
    captured[[cluster_type]] <<- list(parent_job_id = parent_job_id, force = force)
    if (cluster_type == "functional") {
      return(list(skipped = TRUE, reason = "Job creation failed: x"))
    }
    list(job_id = "job-phenotype", status = "accepted", duplicate = FALSE)
  }

  result <- env$svc_llm_admin_regenerate(
    cluster_type = "all", force = "true", load_clusters = ready_clusters, trigger = trigger
  )

  expect_equal(result$http_status, 202)
  expect_equal(result$body$status, "accepted")
  expect_equal(result$body$cluster_types, c("functional", "phenotype"))
  expect_true(result$body$force)
  # The id of a queued job, which the status endpoint knows.
  expect_equal(result$body$job_id, "job-phenotype")
  expect_equal(result$body$status_url, "/api/jobs/job-phenotype/status")
  expect_true(result$body$results$functional$skipped)
  expect_equal(result$body$results$phenotype$status_url, "/api/jobs/job-phenotype/status")

  expect_true(captured$functional$force)
  expect_true(captured$phenotype$force)
  expect_equal(captured$functional$parent_job_id, captured$phenotype$parent_job_id)
})

test_that("regenerate does not claim acceptance when no job was queued", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_regenerate(
    cluster_type = "functional", load_clusters = ready_clusters,
    trigger = function(...) list(skipped = TRUE, reason = "Job creation failed: x")
  )
  expect_equal(result$http_status, 200)
  expect_equal(result$body$status, "skipped")
  expect_null(result$body$job_id)
  expect_match(result$body$results$functional$reason, "Job creation failed")
})

test_that("regenerate defaults force to FALSE and only drives the single requested cluster type", {
  env <- build_llm_admin_service_env()
  calls <- character()
  trigger <- function(clusters, cluster_type, parent_job_id, force = FALSE) {
    calls <<- c(calls, cluster_type)
    expect_false(force)
    list(job_id = "job-x")
  }
  result <- env$svc_llm_admin_regenerate(
    cluster_type = "phenotype", load_clusters = ready_clusters, trigger = trigger
  )
  expect_equal(result$http_status, 202)
  expect_equal(calls, "phenotype")
})

test_that("regenerate never recomputes clustering: the service source has no direct clustering calls", {
  # Complements the endpoint-level static guard in test-unit-llm-regenerate.R.
  src <- paste(
    readLines(file.path(get_api_dir(), "services", "llm-admin-endpoint-service.R"), warn = FALSE),
    collapse = "\n"
  )
  expect_false(grepl("gen_mca_clust_obj_mem", src, fixed = TRUE))
  expect_false(grepl("gen_string_clust_obj_mem", src, fixed = TRUE))
  expect_true(grepl("load_clusters = llm_regenerate_load_clusters", src, fixed = TRUE))
})

# =============================================================================
# POST /cache/<id>/validate — attribution
# =============================================================================

test_that("validate_cache rejects an invalid action with 400", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_validate_cache(5L, "delete", user_id = 1L)
  expect_equal(result$http_status, 400)
  expect_equal(result$body$error, "INVALID_ACTION")
})

test_that("validate_cache returns 404 for an unknown cache entry", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(
    update_validation_status = function(cache_id, validation_status, validated_by = NULL) "not_found"
  ), {
    result <- env$svc_llm_admin_validate_cache(5L, "validate", user_id = 1L)
    expect_equal(result$http_status, 404)
    expect_equal(result$body$error, "CACHE_ENTRY_NOT_FOUND")
  })
})

test_that("validate_cache attributes validated_by to the caller's user_id", {
  env <- build_llm_admin_service_env()
  captured <- new.env()
  with_env_mocks(env, list(
    update_validation_status = function(cache_id, validation_status, validated_by = NULL) {
      captured$cache_id <- cache_id
      captured$validation_status <- validation_status
      captured$validated_by <- validated_by
      "updated"
    }
  ), {
    result <- env$svc_llm_admin_validate_cache("5", "reject", user_id = 42L)
    expect_equal(result$http_status, 200)
    expect_equal(result$body$validation_status, "rejected")
    expect_equal(result$body$cache_id, 5L)
    expect_equal(result$body$message, "Cache entry rejected")
  })
  expect_identical(captured$validated_by, 42L)
  expect_equal(captured$validation_status, "rejected")
  expect_equal(captured$cache_id, 5L)
})

test_that("validate_cache answers 409 for an entry that a newer one replaced", {
  env <- build_llm_admin_service_env()
  with_env_mocks(env, list(
    update_validation_status = function(cache_id, validation_status, validated_by = NULL) "superseded"
  ), {
    result <- env$svc_llm_admin_validate_cache(5L, "validate")
  })
  expect_equal(result$http_status, 409)
  expect_equal(result$body$error, "CACHE_ENTRY_SUPERSEDED")
})

test_that("reset_config removes the stored model and names the one that applies", {
  env <- build_llm_admin_service_env()
  deleted <- NULL
  env$llm_setting_delete <- function(key) deleted <<- key
  result <- env$svc_llm_admin_reset_config()
  expect_equal(deleted, "gemini_model")
  expect_equal(result$model, "gemini-3.5-flash")
  expect_equal(result$source, "default")
})

test_that("validate_cache leaves validated_by NULL when no user_id is supplied", {
  env <- build_llm_admin_service_env()
  captured <- new.env()
  with_env_mocks(env, list(
    update_validation_status = function(cache_id, validation_status, validated_by = NULL) {
      captured$validated_by <- validated_by
      "updated"
    }
  ), {
    env$svc_llm_admin_validate_cache(1L, "validate", user_id = NULL)
  })
  expect_null(captured$validated_by)
})

# =============================================================================
# GET /prompts
# =============================================================================

test_that("get_prompts delegates to llm_prompt_examples()", {
  env <- build_llm_admin_service_env()
  result <- env$svc_llm_admin_get_prompts()
  expect_true("functional_generation" %in% names(result))
})

# =============================================================================
# Service prefix invariant
# =============================================================================

test_that("all exported service functions keep the svc_llm_admin_ prefix", {
  env <- build_llm_admin_service_env()
  exported <- c(
    "svc_llm_admin_runtime_config", "svc_llm_admin_get_config", "svc_llm_admin_update_config",
    "svc_llm_admin_cache_stats", "svc_llm_admin_cache_summaries", "svc_llm_admin_clear_cache",
    "svc_llm_admin_regenerate", "svc_llm_admin_generation_logs", "svc_llm_admin_validate_cache",
    "svc_llm_admin_get_prompts"
  )
  for (name in exported) {
    expect_true(is.function(get(name, envir = env)), info = name)
  }
})
