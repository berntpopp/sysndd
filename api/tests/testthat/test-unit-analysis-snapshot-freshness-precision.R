# A snapshot must hold what the current rows say, at the precision they were computed with.

for (f in c("functions/analysis-snapshot-presets.R", "functions/analysis-snapshot-repository.R",
            "functions/analysis-snapshot-rows.R", "functions/analyses-functions.R",
            "functions/analysis-snapshot-builder.R")) {
  source_api_file(f, local = FALSE)
}

test_that("the correlation snapshot is computed, not read from the request cache", {
  env <- new.env(parent = globalenv())
  for (f in c("analysis-snapshot-presets.R", "analysis-snapshot-rows.R", "analysis-snapshot-builder.R")) {
    source(file.path(get_api_dir(), "functions", f), local = env)
  }
  env$generate_phenotype_correlations_mem <- function(...) stop("stale cache entry")
  env$generate_phenotype_correlations <- function(filter, min_abs_correlation = NULL) {
    tibble::tibble(x = "A", x_id = "HP:1", y = "B", y_id = "HP:2", value = 0.25)
  }
  payload <- env$analysis_snapshot_build_payload("phenotype_correlations", list())
  expect_equal(payload$correlations$value, 0.25)
})

test_that("stored cluster rows keep small p-values", {
  clusters <- tibble::tibble(
    cluster = 1L, cluster_size = 2L, hash_filter = "h1",
    identifiers = list(tibble::tibble(hgnc_id = c("HGNC:1", "HGNC:2"), symbol = c("A", "B"))),
    term_enrichment = list(tibble::tibble(category = "Process", term = "GO:1", fdr = 1.234567890123e-12))
  )
  built <- analysis_snapshot_build_cluster_rows(clusters, cluster_kind = "functional")
  json <- paste(unlist(lapply(built$clusters, as.character)), collapse = " ")
  expect_match(json, "1.234567890123e-12", fixed = TRUE)
})

test_that("payloads that differ past the fourth decimal get different hashes", {
  hash_of <- function(value) {
    analysis_snapshot_payload_hash(list(kind = "correlations", correlations = tibble::tibble(value = value)))
  }
  expect_false(identical(hash_of(0.12341), hash_of(0.12342)))
  expect_identical(hash_of(0.12341), hash_of(0.12341))
})

test_that("the public preset identities do not depend on number formatting", {
  # Changing one of these orphans every published snapshot of that preset.
  presets <- analysis_snapshot_supported_presets()
  expect_gt(length(presets), 0L)
  for (preset in presets) {
    params <- analysis_snapshot_normalize_params(preset$analysis_type, list())$params
    expect_identical(
      analysis_snapshot_canonical_json(params),
      as.character(jsonlite::toJSON(params, auto_unbox = TRUE, null = "null", dataframe = "rows")),
      info = preset$analysis_type
    )
  }
})
