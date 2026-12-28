## -------------------------------------------------------------------##
# api/bootstrap/setup_workers.R
#
# Part of the Phase D.D6 extract-bootstrap refactor.
#
# Initialises the mirai daemon pool and pre-loads every package /
# source file that background jobs (HGNC/PubTator/ontology/LLM)
# need to execute standalone.
#
# IMPORTANT (from CLAUDE.md): mirai workers have no access to the
# main process's application context. Each daemon sources the
# files listed here ONCE at daemon start-up. If code run inside a
# daemon changes, the api container must be restarted so the
# daemon re-sources the updated file from disk.
#
# IMPORTANT (package order): Load packages that mask dplyr::select
# FIRST (STRINGdb, biomaRt → AnnotationDbi), then dplyr/tidyverse
# LAST so their functions win. Do NOT reorder the everywhere({...})
# block — the ordering is a deliberate workaround for a long-
# standing namespace-shadowing bug documented in CLAUDE.md.
## -------------------------------------------------------------------##

#' Start the mirai daemon pool and pre-source worker dependencies.
#'
#' `MIRAI_WORKERS` governs daemon count (default 0, clamped 0–8).
#' Tune for host RAM — see CLAUDE.md "Memory / Worker Tuning".
#'
#' @return A list describing the worker configuration (for
#'   logging / diagnostics): `count` (daemon count) and
#'   `dispatcher` (TRUE when dispatcher mode is enabled).
#' @export
bootstrap_setup_workers <- function() {
  worker_count <- as.integer(Sys.getenv("MIRAI_WORKERS", "0"))

  # Handle NA from invalid input (e.g., "abc")
  if (is.na(worker_count)) worker_count <- 0L

  # Validate bounds (minimum 0, maximum 8)
  worker_count <- max(0L, min(worker_count, 8L))

  if (worker_count == 0L) {
    message(sprintf(
      "[%s] Mirai daemon pool disabled (MIRAI_WORKERS=0)",
      Sys.time()
    ))
    return(list(
      count = 0L,
      dispatcher = FALSE
    ))
  }

  mirai::daemons(
    n = worker_count,
    dispatcher = TRUE, # Enable for variable-length jobs
    autoexit = tools::SIGINT
  )
  message(sprintf(
    "[%s] Started mirai daemon pool with %d workers",
    Sys.time(), worker_count
  ))

  # Export required packages and functions to all daemons.
  # NOTE: Load packages that mask dplyr::select FIRST (STRINGdb, biomaRt
  # load AnnotationDbi), then load dplyr/tidyverse LAST so their
  # functions win. Do not reorder — see module header.
  mirai::everywhere({
    library(DBI)
    library(RMariaDB)
    library(STRINGdb)
    library(biomaRt)
    library(FactoMineR)
    library(factoextra)
    library(cluster)
    library(igraph)
    library(digest)
    library(jsonlite)
    library(openssl)
    library(httr2)
    library(memoise)
    library(cachem)
    library(dplyr)
    library(tidyr)
    library(tibble)
    library(stringr)
    library(purrr)
    library(readr)
    library(logger)
    # Load ellmer for LLM functionality (optional - graceful degradation if not available)
    if (requireNamespace("ellmer", quietly = TRUE)) {
      library(ellmer)
    }
    # Load pdftools for PDF parsing in comparisons update (optional)
    if (requireNamespace("pdftools", quietly = TRUE)) {
      library(pdftools)
    }
    # Source data-helpers (generate_panel_hash, generate_json_hash, generate_function_hash, etc.)
    source("/app/functions/data-helpers.R", local = FALSE)
    # Source entity-helpers (nest_gene_tibble, nest_pubtator_gene_tibble, etc.)
    source("/app/functions/entity-helpers.R", local = FALSE)
    # Source file functions (check_file_age, get_newest_file)
    source("/app/functions/file-functions.R", local = FALSE)
    # Source the analysis functions (gen_string_clust_obj, gen_mca_clust_obj)
    source("/app/functions/analysis-string-channels.R", local = FALSE)
    source("/app/functions/analysis-cache-fingerprint.R", local = FALSE)
    source("/app/functions/analyses-functions.R", local = FALSE)
    # #630: registry + classifier BEFORE the phenotype paths that consume them
    # for the MCA quantitative supplementary counts (mirai parity with
    # bootstrap/load_modules.R).
    source("/app/functions/syndromicity-registry.R", local = FALSE)
    source("/app/functions/syndromicity-classify.R", local = FALSE)
    source("/app/functions/syndromicity-repository.R", local = FALSE)
    source("/app/functions/syndromicity-snapshot.R", local = FALSE)
    source("/app/functions/analysis-phenotype-mca-prep.R", local = FALSE)
    source("/app/functions/analysis-phenotype-consolidation.R", local = FALSE)
    source("/app/functions/analysis-phenotype-functions.R", local = FALSE)
    source("/app/functions/analysis-null-models.R", local = FALSE)
    source("/app/functions/analysis-phenotype-missingness.R", local = FALSE)
    source("/app/functions/analysis-cluster-validation.R", local = FALSE)
    source("/app/functions/analysis-network-functions.R", local = FALSE)
    source("/app/functions/analysis-network-layout-functions.R", local = FALSE)
    # Source shared external proxy infrastructure (validate_gene_symbol, cache backends, throttle)
    # #344: per-request external-time state + lane identity (sourced first).
    source("/app/functions/external-proxy-request-state.R", local = FALSE)
    source("/app/functions/external-proxy-circuit-breaker.R", local = FALSE)
    source("/app/functions/external-proxy-functions.R", local = FALSE)
    # Source gnomAD proxy functions (fetch_gnomad_constraints + memoised wrapper)
    source("/app/functions/external-proxy-gnomad.R", local = FALSE)
    source("/app/functions/external-proxy-gnomad-clinvar.R", local = FALSE)
    source("/app/functions/external-proxy-clinvar-traits.R", local = FALSE)
    # Source batched gnomAD GraphQL fallback (used by HGNC enrichment for chrX/Y/M genes
    # absent from the autosomes-only bulk constraint TSV). Load order: depends on
    # external-proxy-functions.R (cache_static, validate_gene_symbol) sourced earlier.
    source("/app/functions/external-proxy-gnomad-batch.R", local = FALSE)
    # Source gnomAD/AlphaFold enrichment functions for HGNC update pipeline
    source("/app/functions/hgnc-enrichment-gnomad.R", local = FALSE)
    # Source HGNC functions (update_process_hgnc_data)
    source("/app/functions/import-guards.R", local = FALSE)
    source("/app/functions/hgnc-functions.R", local = FALSE)
    # Source Ensembl functions (gene_coordinates_from_ensembl, gene_coordinates_from_symbol)
    source("/app/functions/ensembl-functions.R", local = FALSE)
    # Source db-helpers for parameterized queries
    source("/app/functions/db-transaction-scope.R", local = FALSE)
    source("/app/functions/db-helpers.R", local = FALSE)
    source("/app/functions/db-bulk-insert.R", local = FALSE)
    source("/app/functions/hgnc-store.R", local = FALSE)
    # Source metadata refresh helpers for rollback-safe table replacement
    source("/app/functions/metadata-refresh.R", local = FALSE)
    # Source durable async-job repository for worker-side lease/progress operations
    source("/app/functions/async-job-repository.R", local = FALSE)
    # Runtime DB-credential resolver + historical-payload scrub (#535 P1-1):
    # handlers resolve creds from runtime `dw`, never from the job payload.
    source("/app/functions/async-job-db-config.R", local = FALSE)
    source("/app/functions/async-job-payload-scrub.R", local = FALSE)
    source("/app/functions/async-job-restore-cleanup.R", local = FALSE)
    # Source durable async-job runtime helpers before the compatibility shim
    source("/app/functions/async-job-progress.R", local = FALSE)
    source("/app/functions/async-job-network-layout-handlers.R", local = FALSE)
    source("/app/functions/analysis-snapshot-presets.R", local = FALSE)
    source("/app/functions/analysis-snapshot-repository.R", local = FALSE)
    source("/app/functions/analysis-snapshot-prune-helpers.R", local = FALSE)
    source("/app/functions/analysis-snapshot-coherence.R", local = FALSE)
    source("/app/functions/analysis-snapshot-dependencies.R", local = FALSE)
    # Additive generator provenance (#585); sourced after analysis-cache-fingerprint.R
    # (CLUSTER_LOGIC_VERSION, above) and before the builder (its consumer).
    source("/app/functions/analysis-snapshot-provenance-generator.R", local = FALSE)
    source("/app/functions/analysis-snapshot-rows.R", local = FALSE)
    source("/app/functions/analysis-snapshot-builder.R", local = FALSE)
    source("/app/functions/analysis-reproducibility.R", local = FALSE)
    source("/app/functions/async-job-analysis-snapshot-handlers.R", local = FALSE)
    source("/app/functions/async-job-omim-apply.R", local = FALSE)
    source("/app/functions/async-job-force-apply-payload.R", local = FALSE)
    source("/app/functions/async-job-provider-handlers.R", local = FALSE)
    source("/app/functions/async-job-maintenance-handlers.R", local = FALSE)
    # #574: .async_job_run_clustering uses clustering_result_meta() (source before the handlers).
    source("/app/functions/clustering-gene-universe.R", local = FALSE)
    source("/app/functions/async-job-handlers.R", local = FALSE)
    source("/app/functions/async-job-worker.R", local = FALSE)
    # Source transitional progress shim for legacy mirai async code paths
    source("/app/functions/job-progress.R", local = FALSE)
    # Source PubTator functions for async update jobs (client + parser before orchestrator)
    source("/app/functions/pubtator-client.R", local = FALSE)
    source("/app/functions/pubtator-page-walk.R", local = FALSE)
    source("/app/functions/pubtator-parser.R", local = FALSE)
    source("/app/functions/pubtator-store.R", local = FALSE)
    source("/app/functions/pubtator-functions.R", local = FALSE)
    # Source OMIM functions (download_genemap2, parse_genemap2) for comparisons
    source("/app/functions/omim-functions.R", local = FALSE)
    # Source comparisons functions for async comparisons update jobs
    source("/app/functions/comparisons-sources.R", local = FALSE)
    source("/app/functions/comparisons-parsers.R", local = FALSE)
    source("/app/functions/comparisons-omim.R", local = FALSE)
    source("/app/functions/comparisons-functions.R", local = FALSE)
    # Source LLM-related functions for async LLM batch generation jobs
    source("/app/functions/llm-summary-config.R", local = FALSE)
    source("/app/functions/llm-cache-repository.R", local = FALSE)
    source("/app/functions/llm-rate-limiter.R", local = FALSE)
    source("/app/functions/llm-types.R", local = FALSE)
    source("/app/functions/llm-settings-repository.R", local = FALSE)
    source("/app/functions/llm-model-config.R", local = FALSE)
    source("/app/functions/llm-client.R", local = FALSE)
    source("/app/functions/llm-service.R", local = FALSE)
    source("/app/functions/llm-judge-prompts.R", local = FALSE)
    source("/app/functions/llm-judge.R", local = FALSE)
    source("/app/functions/llm-batch-cluster-data.R", local = FALSE)
    source("/app/functions/llm-batch-generator.R", local = FALSE)
  })
  message(sprintf(
    "[%s] Exported packages and functions to mirai daemons",
    Sys.time()
  ))

  list(count = worker_count, dispatcher = TRUE)
}
