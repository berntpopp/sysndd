# Routes that serve p-values or FDRs, called through routers built from the endpoint
# files, so the response passes the serializer the route really declares. jsonlite's
# default of four decimals would send 4e-5 as 0.

local_globals <- function(values, env = parent.frame()) {
  force(env)
  lapply(names(values), function(name) {
    had <- exists(name, envir = globalenv(), inherits = FALSE)
    old <- if (had) base::get(name, envir = globalenv()) else NULL
    assign(name, values[[name]], envir = globalenv())
    withr::defer(
      if (had) assign(name, old, envir = globalenv()) else rm(list = name, envir = globalenv()),
      envir = env
    )
  })
  invisible(NULL)
}

endpoint_get <- function(file, path, query = "", role = NULL) {
  router <- withr::with_dir(
    get_api_dir(), suppressMessages(plumber::plumb(file.path("endpoints", file)))
  )
  req <- new.env()
  req$REQUEST_METHOD <- "GET"
  req$PATH_INFO <- path
  req$QUERY_STRING <- query
  req$HTTP_HOST <- "localhost"
  req$user_role <- role
  req$rook.input <- list(read_lines = function() "", read = function(...) raw(), rewind = function() NULL)
  res <- withr::with_dir(get_api_dir(), router$call(req))
  text <- if (is.raw(res$body)) rawToChar(res$body) else as.character(res$body)
  list(status = res$status, body = jsonlite::fromJSON(text, simplifyVector = FALSE))
}

test_that("the public clustering routes keep small p-values", {
  clusters <- function(type) {
    if (identical(type, "functional_clusters")) {
      tibble::tibble(
        cluster = "1", hash_filter = "h1",
        term_enrichment = list(tibble::tibble(term = "GO:1", fdr = 4e-5, p_value = 0.00049))
      )
    } else {
      tibble::tibble(cluster = "1", quali_inp_var = list(tibble::tibble(variable = "x", p.value = 4e-5)))
    }
  }
  local_globals(list(
    service_analysis_snapshot_read = function(analysis_type, params) {
      list(status = 200L, body = list(clusters = clusters(analysis_type)))
    }
  ))
  functional <- endpoint_get("analysis_endpoints.R", "/functional_clustering")
  expect_equal(functional$status, 200L)
  term <- functional$body$clusters[[1]]$term_enrichment[[1]]
  expect_identical(term$fdr, 4e-5)
  expect_identical(term$p_value, 0.00049)

  phenotype <- endpoint_get("analysis_endpoints.R", "/phenotype_clustering")
  expect_identical(phenotype$body$clusters[[1]]$quali_inp_var[[1]]$p.value, 4e-5)
})

test_that("cluster summaries keep the average FDR", {
  local_globals(list(
    require_role = function(...) TRUE,
    get_cached_summary = function(...) {
      tibble::tibble(
        cache_id = 1L, cluster_type = "functional", cluster_hash = "abc", model_name = "m",
        created_at = "2026-01-01", validation_status = "validated",
        summary_json = '{"summary":"s","derived_confidence":{"avg_fdr":4e-05}}'
      )
    },
    svc_llm_admin_cache_summaries = function(...) list(data = list(list(avg_fdr = 4e-5))),
    svc_llm_admin_generation_logs = function(...) list(data = list(list(avg_fdr = 4e-5)))
  ))
  for (path in c("/functional_cluster_summary", "/phenotype_cluster_summary")) {
    out <- endpoint_get("analysis_endpoints.R", path, "?cluster_hash=abc&cluster_number=1")
    expect_equal(out$status, 200L, info = path)
    expect_identical(out$body$summary_json$derived_confidence$avg_fdr[[1]], 4e-5, info = path)
  }
  for (path in c("/cache/summaries", "/logs")) {
    admin <- endpoint_get("llm_admin_endpoints.R", path, role = "Administrator")
    expect_identical(admin$body$data[[1]]$avg_fdr[[1]], 4e-5, info = path)
  }
})

test_that("a full job result keeps small p-values", {
  local_globals(list(
    svc_job_get_status = function(job_id, result_mode, req, res) {
      list(status = "completed", result = list(fdr = 4e-5, mode = result_mode))
    }
  ))
  out <- endpoint_get("jobs_endpoints.R", "/job-1/status", "?result_mode=full")
  expect_identical(out$body$result$mode, "full")
  expect_identical(out$body$result$fdr, 4e-5)
})

test_that("the PubTator gene list keeps small p-values", {
  source_api_file("bootstrap/init_globals.R", local = FALSE)
  local_globals(list(
    serializers = withr::with_dir(get_api_dir(), bootstrap_init_globals())$serializers,
    svc_publication_pubtator_genes = function(...) {
      list(data = tibble::tibble(gene_symbol = "ARID1B", fisher_p = 0.00049, fdr_bh = 4e-5))
    }
  ))
  row <- endpoint_get("publication_endpoints.R", "/pubtator/genes")$body$data[[1]]
  expect_identical(row$fisher_p, 0.00049)
  expect_identical(row$fdr_bh, 4e-5)
})
