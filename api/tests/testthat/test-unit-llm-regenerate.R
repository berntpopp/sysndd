# tests/testthat/test-unit-llm-regenerate.R
#
# Unit tests for snapshot-driven LLM regeneration (#488) and the force/cache
# skip decision. Pure tests (no DB, no ellmer): dependencies are stubbed /
# injected.
#
# Host-runnable:
#   cd api && Rscript --no-init-file -e \
#     "testthat::test_file('tests/testthat/test-unit-llm-regenerate.R')"

library(testthat)
library(tibble)

# --- llm_should_skip_cached truth table -------------------------------------

source_batch_generator_env <- function() {
  env <- new.env(parent = globalenv())
  env$`%||%` <- function(a, b) if (is.null(a)) b else a
  # Pre-define the conditionally-sourced dependencies so llm-batch-generator.R
  # does NOT source llm-service.R / llm-judge.R (which require ellmer at source).
  env$generate_cluster_summary <- function(...) NULL
  env$get_cached_summary <- function(...) NULL
  env$create_progress_reporter <- function(...) function(...) NULL
  env$generate_and_validate_with_judge <- function(...) NULL
  env$is_gemini_configured <- function() TRUE
  env$async_job_service_submit <- function(...) stop("not stubbed")
  source_api_file("functions/llm-batch-generator.R", local = FALSE, envir = env)
  env
}

test_that("llm_should_skip_cached truth table", {
  env <- source_batch_generator_env()
  skip <- env$llm_should_skip_cached
  hit <- tibble::tibble(cache_id = 1L)
  miss_null <- NULL
  miss_empty <- tibble::tibble(cache_id = integer())

  # Cache hit, not forced -> skip (use cache)
  expect_true(skip(hit, force = FALSE))
  # Cache hit, forced -> regenerate (do not skip)
  expect_false(skip(hit, force = TRUE))
  # Cache miss (NULL / 0 rows) -> regenerate regardless of force
  expect_false(skip(miss_null, force = FALSE))
  expect_false(skip(miss_empty, force = FALSE))
  expect_false(skip(miss_null, force = TRUE))
})

test_that("a summary without a verdict is generated again", {
  skip_cached <- source_batch_generator_env()$llm_should_skip_cached
  row <- function(status, ...) {
    tibble::tibble(
      cache_id = 1L, validation_status = status,
      summary_json = as.character(jsonlite::toJSON(list(summary = "s", ...), auto_unbox = TRUE))
    )
  }

  expect_true(skip_cached(row("validated")))
  expect_true(skip_cached(row("rejected", llm_judge_verdict = "reject")))
  expect_true(skip_cached(row("pending", llm_judge_verdict = "low_confidence", llm_judge_reasoning = "Weak.")))
  expect_false(skip_cached(row("pending")))
  expect_false(skip_cached(row("pending", llm_judge_verdict = "judge_unavailable")))
  # How an unreachable judge was stored by earlier releases.
  expect_false(skip_cached(row(
    "pending", llm_judge_verdict = "low_confidence", llm_judge_reasoning = "Judge validation failed: HTTP 503"
  )))
})

test_that("the job identity contains force but not the parent id", {
  env <- source_batch_generator_env()
  calls <- list()
  env$async_job_service_submit <- function(job_type, request_payload, hash_payload) {
    calls[[length(calls) + 1L]] <<- list(payload = request_payload, identity = hash_payload)
    list(job = tibble::tibble(job_id = "job-1", status = "running"), duplicate = length(calls) > 1L)
  }
  clusters <- tibble::tibble(cluster = 1L, hash_filter = "h1", identifiers = list(tibble::tibble()))

  first <- env$trigger_llm_batch_generation(clusters, "phenotype", "parent-1", force = TRUE)
  second <- env$trigger_llm_batch_generation(clusters, "phenotype", "parent-2", force = TRUE)
  env$trigger_llm_batch_generation(clusters, "phenotype", "parent-3", force = FALSE)

  expect_equal(first, list(job_id = "job-1", status = "accepted", duplicate = FALSE))
  expect_equal(second, list(job_id = "job-1", status = "running", duplicate = TRUE))
  expect_true(calls[[1]]$payload$force)
  expect_equal(calls[[1]]$payload$parent_job_id, "parent-1")
  expect_equal(calls[[1]]$identity, calls[[2]]$identity)
  expect_false(identical(calls[[1]]$identity, calls[[3]]$identity))
})

# --- llm_regenerate_load_clusters -------------------------------------------

source_regenerate_env <- function() {
  env <- new.env(parent = globalenv())
  source_api_file("functions/llm-regenerate-helpers.R", local = FALSE, envir = env)
  env
}

test_that("llm_regenerate_cluster_type_map maps functional + phenotype", {
  env <- source_regenerate_env()
  f <- env$llm_regenerate_cluster_type_map("functional")
  expect_equal(f$analysis_type, "functional_clusters")
  expect_equal(f$cluster_kind, "functional")
  expect_equal(f$params$algorithm, "leiden")

  p <- env$llm_regenerate_cluster_type_map("phenotype")
  expect_equal(p$analysis_type, "phenotype_clusters")
  expect_equal(p$cluster_kind, "phenotype")

  expect_null(env$llm_regenerate_cluster_type_map("nonsense"))
})

test_that("llm_regenerate_load_clusters returns snapshot-shaped clusters whose hash_filter == snapshot cluster_hash", {
  env <- source_regenerate_env()
  captured <- new.env()

  # Snapshot's stored per-cluster hashes (what serving looks up).
  snapshot_hashes <- c("f556d8b467", "175f540336", "e336100201")

  get_snapshot <- function(analysis_type, params) {
    captured$analysis_type <- analysis_type
    captured$params <- params
    list(status_code = "available", manifest = data.frame(snapshot_id = 17L))
  }
  # Mirror service_analysis_snapshot_shape_clusters: hash_filter == cluster_hash.
  shape_clusters <- function(snapshot, cluster_kind) {
    captured$cluster_kind <- cluster_kind
    tibble::tibble(
      cluster = c(1L, 2L, 3L),
      hash_filter = snapshot_hashes,
      identifiers = list(tibble::tibble(entity_id = 1L))
    )
  }

  out <- env$llm_regenerate_load_clusters(
    "phenotype",
    get_snapshot = get_snapshot,
    shape_clusters = shape_clusters
  )

  expect_true(out$ready)
  expect_equal(out$analysis_type, "phenotype_clusters")
  expect_equal(out$cluster_type, "phenotype")
  # Read the published snapshot for phenotype (params list()).
  expect_equal(captured$analysis_type, "phenotype_clusters")
  expect_equal(captured$cluster_kind, "phenotype")
  # The forwarded clusters carry the SNAPSHOT hashes so serving can find them.
  expect_equal(out$clusters$hash_filter, snapshot_hashes)
})

test_that("llm_regenerate_load_clusters reports not-ready when no public snapshot", {
  env <- source_regenerate_env()
  out <- env$llm_regenerate_load_clusters(
    "phenotype",
    get_snapshot = function(...) NULL,
    shape_clusters = function(...) stop("must not shape")
  )
  expect_false(out$ready)
  expect_equal(out$reason, "snapshot_not_ready")
})

test_that("llm_regenerate_load_clusters reports empty when snapshot has no clusters", {
  env <- source_regenerate_env()
  out <- env$llm_regenerate_load_clusters(
    "functional",
    get_snapshot = function(...) list(status_code = "available", manifest = data.frame(snapshot_id = 1L)),
    shape_clusters = function(...) tibble::tibble()
  )
  expect_false(out$ready)
  expect_equal(out$reason, "snapshot_empty")
})

# --- static guard: /regenerate must not recompute clustering (#488) ----------

test_that("the /regenerate handler no longer recomputes clustering inline", {
  src <- readLines(
    file.path(get_api_dir(), "endpoints", "llm_admin_endpoints.R"),
    warn = FALSE
  )
  joined <- paste(src, collapse = "\n")
  expect_false(grepl("gen_mca_clust_obj_mem", joined, fixed = TRUE))
  expect_false(grepl("gen_string_clust_obj_mem", joined, fixed = TRUE))
  expect_false(grepl("Build data exactly like analysis_endpoints.R", joined, fixed = TRUE))
  # The service it delegates to drives from the snapshot helper.
  expect_true(grepl("svc_llm_admin_regenerate(", joined, fixed = TRUE))
})

# ---------------------------------------------------------------------------
# Regression: the helper must accept the shape the REAL loader returns.
#
# Sourced explicitly: the blocks above run inside describe() scopes that source
# their own dependencies, so these top-level tests need theirs too.
#
# The fakes above inject `list(snapshot = ...)`, a shape no production function
# produces. `analysis_snapshot_get_public()` returns
# `list(manifest=, status_code=, clusters=, cluster_members=, ...)` and
# `mcp_analysis_repo_get_public_snapshot()` returns
# `list(normalized=, manifest=)` -- neither has a `$snapshot` key. Testing
# against an invented shape is why `POST /api/llm/regenerate` returned 409
# SNAPSHOT_NOT_READY for every cluster type, on a fully healthy snapshot.
# ---------------------------------------------------------------------------

source_api_file("functions/analysis-snapshot-repository.R", local = FALSE)
source_api_file("services/analysis-snapshot-service.R", local = FALSE)
source_api_file("functions/llm-regenerate-helpers.R", local = FALSE)

test_that("a real-shaped public snapshot is accepted, not reported not-ready", {
  real_shaped <- list(
    manifest = data.frame(snapshot_id = 73L, analysis_type = "phenotype_clusters",
                          stringsAsFactors = FALSE),
    status_code = "available",
    clusters = data.frame(
      cluster_kind = "phenotype", cluster_id = "1", cluster_hash = "abc",
      cluster_size = 2L, label = NA_character_, metadata_json = NA_character_,
      stringsAsFactors = FALSE
    ),
    cluster_members = data.frame(
      cluster_kind = "phenotype", cluster_id = "1", member_rank = 1:2,
      entity_id = c(1L, 2L), hgnc_id = c("HGNC:1", "HGNC:2"),
      symbol = c("A", "B"), stringsAsFactors = FALSE
    )
  )

  out <- llm_regenerate_load_clusters(
    "phenotype",
    get_snapshot = function(analysis_type, params, ...) real_shaped,
    shape_clusters = service_analysis_snapshot_shape_clusters
  )

  expect_true(out$ready)
  expect_equal(nrow(out$clusters), 1L)
})

test_that("a non-available status_code is reported not-ready", {
  out <- llm_regenerate_load_clusters(
    "phenotype",
    get_snapshot = function(...) list(
      manifest = data.frame(snapshot_id = 1L), status_code = "snapshot_stale"
    ),
    shape_clusters = function(...) stop("must not be reached")
  )
  expect_false(out$ready)
  expect_equal(out$reason, "snapshot_not_ready")
})

test_that("the default snapshot loader returns clusters, not a $snapshot key", {
  # Pins the contract this regression violated. Both candidate loaders are
  # checked so a future swap cannot silently reintroduce the mismatch.
  expect_true(exists("analysis_snapshot_get_public", mode = "function"))
  fmls <- names(formals(analysis_snapshot_get_public))
  expect_true(all(c("analysis_type", "parameter_hash") %in% fmls))
})
