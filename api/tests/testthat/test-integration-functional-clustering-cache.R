# What the cached functional clustering, the network built from it and the phenotype
# correlations are keyed on, and which work they share. Real clustering on a synthetic
# exp+db edge file; the tables are temporary, so nothing survives the connection.

local_functional_clustering_runtime <- function(env = parent.frame()) {
  force(env)
  suppressWarnings(suppressMessages({
    library(dplyr)
    library(tibble)
    library(tidyr)
    library(purrr)
    library(stringr)
  }))
  for (f in c(
    "functions/analysis-string-channels.R", "functions/analysis-cache-fingerprint.R",
    "functions/analyses-functions.R", "functions/analysis-network-functions.R"
  )) {
    source_api_file(f, local = FALSE, envir = globalenv())
  }
  calls <- new.env()
  calls$enrichment <- 0L
  stubs <- list(
    post_db_hash = function(x, ...) list(links = list(hash = digest::digest(sort(x$symbol)))),
    gen_string_enrich_tib = function(hgnc_list) {
      calls$enrichment <- calls$enrichment + 1L
      tibble::tibble(category = "Process", term = "GO:1", fdr = 0.01)
    }
  )
  for (name in names(stubs)) local_global(name, stubs[[name]], env)
  local_global("gen_string_clust_obj_mem", memoise::memoise(gen_string_clust_obj), env)
  calls
}

local_global <- function(name, value, env) {
  force(name)
  had <- exists(name, envir = globalenv(), inherits = FALSE)
  old <- if (had) base::get(name, envir = globalenv()) else NULL
  assign(name, value, envir = globalenv())
  withr::defer(
    if (had) assign(name, old, envir = globalenv()) else rm(list = name, envir = globalenv()),
    envir = env
  )
}

# `sizes` complete communities, joined by single weak links.
clique_fixture <- function(sizes, dir) {
  ids <- lapply(seq_along(sizes), function(i) sprintf("9606.C%dP%02d", i, seq_len(sizes[[i]])))
  pairs <- lapply(ids, function(x) if (length(x) > 1L) t(utils::combn(x, 2)))
  inside <- do.call(rbind, pairs)
  bridges <- do.call(rbind, lapply(seq_len(length(ids) - 1L), function(i) c(ids[[i]][1], ids[[i + 1]][1])))
  edges <- data.frame(
    protein1 = c(inside[, 1], bridges[, 1]), protein2 = c(inside[, 2], bridges[, 2]),
    exp_db_score = c(rep(900, nrow(inside)), rep(400, nrow(bridges)))
  )
  file <- file.path(dir, "expdb.txt.gz")
  data.table::fwrite(edges, file, sep = " ", compress = "gzip")
  all_ids <- unlist(ids)
  list(
    file = file, edges = edges,
    id_table = tibble::tibble(
      symbol = paste0("SYM", seq_along(all_ids)),
      hgnc_id = paste0("HGNC:", 100L + seq_along(all_ids)),
      STRING_id = all_ids
    )
  )
}

cluster_genes <- function(clusters) lapply(clusters$identifiers, function(d) sort(d$hgnc_id))

test_that("min_size counts proteins, not the HGNC ids that map to them", {
  skip_if_not_installed("igraph")
  local_functional_clustering_runtime()
  fx <- clique_fixture(c(12L, 9L), withr::local_tempdir())
  withr::local_envvar(STRING_EXPDB_EDGES_FILE = fx$file)
  # The nine-protein community has ten HGNC rows: one protein maps to two genes.
  extra <- dplyr::filter(fx$id_table, STRING_id == "9606.C2P02") |>
    dplyr::mutate(hgnc_id = "HGNC:999", symbol = "TWIN")
  id_table <- dplyr::bind_rows(fx$id_table, extra)

  clusters <- gen_string_clust_obj(
    id_table$hgnc_id, min_size = 10, subcluster = FALSE, enrichment = FALSE, string_id_table = id_table
  )
  expect_equal(nrow(clusters), 1L)
  expect_setequal(clusters$identifiers[[1]]$STRING_id, sprintf("9606.C1P%02d", 1:12))
  # The displayed size stays the number of listed genes.
  kept <- gen_string_clust_obj(
    id_table$hgnc_id, min_size = 9, subcluster = FALSE, enrichment = FALSE, string_id_table = id_table
  )
  expect_setequal(kept$cluster_size, c(12L, 10L))
})

test_that("gene order does not change the partition, and turning enrichment off covers subclusters", {
  skip_if_not_installed("igraph")
  calls <- local_functional_clustering_runtime()
  fx <- clique_fixture(c(14L, 12L, 11L), withr::local_tempdir())
  withr::local_envvar(STRING_EXPDB_EDGES_FILE = fx$file)
  genes <- fx$id_table$hgnc_id
  a <- gen_string_clust_obj(genes, enrichment = FALSE, string_id_table = fx$id_table)
  b <- gen_string_clust_obj(rev(genes), enrichment = FALSE, string_id_table = fx$id_table)
  expect_equal(nrow(a), 3L)
  expect_identical(a, b)
  expect_equal(calls$enrichment, 0L)

  full <- gen_string_clust_obj(genes, string_id_table = fx$id_table)
  expect_gt(calls$enrichment, 3L) # the clusters and their subclusters
  expect_identical(cluster_genes(full), cluster_genes(a))
  expect_true("term_enrichment" %in% names(full$subclusters[[1]]))
})

test_that("the edge file is parsed once per version", {
  skip_if_not_installed("igraph")
  local_functional_clustering_runtime()
  fx <- clique_fixture(c(12L, 9L), withr::local_tempdir())
  ids <- fx$id_table$STRING_id
  first <- string_expdb_subgraph(ids, file = fx$file)
  cached <- .string_expdb_edges_cache$edges
  second <- string_expdb_subgraph(ids[1:12], file = fx$file)
  expect_identical(.string_expdb_edges_cache$edges, cached)
  expect_true(identical(
    data.table::address(.string_expdb_edges_cache$edges), data.table::address(cached)
  ))
  expect_equal(igraph::ecount(second), choose(12, 2))

  # Same result as reading the file afresh, and a replaced file is read again.
  .string_expdb_edges_cache$key <- NULL
  fresh <- string_expdb_subgraph(ids, file = fx$file)
  expect_identical(igraph::as_data_frame(fresh, "both"), igraph::as_data_frame(first, "both"))
  data.table::fwrite(fx$edges[1:3, ], fx$file, sep = " ", compress = "gzip")
  expect_equal(igraph::ecount(string_expdb_subgraph(ids, file = fx$file)), 3L)
})

test_that("the network reuses a cached clustering and otherwise skips the enrichment", {
  skip_if_not_installed("igraph")
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(conn))
  calls <- local_functional_clustering_runtime()
  fx <- clique_fixture(c(14L, 12L, 11L), withr::local_tempdir())
  withr::local_envvar(STRING_EXPDB_EDGES_FILE = fx$file)
  local_global("pool", conn, environment())
  # The query helper takes its connection from a pool; the temporary tables need this one.
  local_global("db_execute_query", function(sql, ...) DBI::dbGetQuery(conn, sql), environment())
  local_global("get_string_db", function(...) {
    list(get_graph = function() string_expdb_subgraph(fx$id_table$STRING_id))
  }, environment())
  # Temporary tables shadow the real table and view for this connection only.
  DBI::dbWriteTable(conn, "non_alt_loci_set", as.data.frame(fx$id_table), temporary = TRUE)
  DBI::dbWriteTable(conn, "ndd_entity_view", data.frame(
    entity_id = seq_len(nrow(fx$id_table)), hgnc_id = rev(fx$id_table$hgnc_id),
    ndd_phenotype = 1L, category = "Definitive"
  ), temporary = TRUE)

  cold <- suppressMessages(gen_network_edges())
  expect_equal(calls$enrichment, 0L)

  # The snapshot builder's call: the same genes, in the canonical order.
  clusters <- generate_functional_clusters()
  after_clustering <- calls$enrichment
  expect_gt(after_clustering, 0L)
  warm <- suppressMessages(gen_network_edges())
  expect_equal(calls$enrichment, after_clustering)

  cold$metadata$layout_time_seconds <- warm$metadata$layout_time_seconds <- NULL
  expect_equal(warm, cold)
  expected <- tidyr::unnest(dplyr::select(clusters, cluster, identifiers), identifiers)
  expect_equal(
    dplyr::arrange(dplyr::select(warm$nodes, hgnc_id, cluster), hgnc_id),
    dplyr::arrange(dplyr::select(expected, hgnc_id, cluster), hgnc_id)
  )
  expect_true(memoise::has_cache(gen_string_clust_obj_mem)(
    canonical_clustering_genes(fx$id_table$hgnc_id), algorithm = "leiden"
  ))
})

test_that("the fingerprint follows the HGNC-to-STRING mapping and the igraph version", {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(conn))
  source_api_file("functions/analysis-string-channels.R", local = FALSE, envir = globalenv())
  source_api_file("functions/analysis-cache-fingerprint.R", local = FALSE, envir = globalenv())
  local_global("pool", conn, environment())
  # The query helper takes its connection from a pool; the temporary table needs this one.
  local_global("db_execute_query", function(sql, ...) DBI::dbGetQuery(conn, sql), environment())
  DBI::dbWriteTable(conn, "non_alt_loci_set", data.frame(
    symbol = c("A", "B", "C"), hgnc_id = c("HGNC:1", "HGNC:2", "HGNC:3"),
    STRING_id = c("9606.P1", "9606.P2", NA)
  ), temporary = TRUE)
  before <- analysis_string_cache_fingerprint()
  expect_match(before, "mapping=2:[0-9A-F]{16}$")
  expect_match(before, paste0("igraph=", utils::packageVersion("igraph")), fixed = TRUE)
  expect_identical(analysis_string_cache_fingerprint(), before)

  # Counts and dates stay the same; only the assignment changes.
  DBI::dbExecute(conn, "UPDATE non_alt_loci_set SET STRING_id = IF(symbol = 'A', '9606.P2', '9606.P1')
                         WHERE symbol IN ('A', 'B')")
  expect_false(identical(analysis_string_cache_fingerprint(), before))
})

test_that("cached network and correlations are recomputed when the curated data changes", {
  source_api_file("functions/analysis-cache-fingerprint.R", local = FALSE, envir = globalenv())
  source_api_file("functions/clustering-gene-universe.R", local = FALSE, envir = globalenv())
  source_api_file("functions/analysis-network-functions.R", local = FALSE, envir = globalenv())
  source_api_file("functions/analysis-phenotype-functions.R", local = FALSE, envir = globalenv())
  version <- "v1"
  local_global("pool", NULL, environment())
  local_global("analysis_snapshot_source_data_version", function(conn = NULL) version, environment())
  reset <- function() rm(list = ls(.clustering_source_data_version_cache), envir = .clustering_source_data_version_cache)
  reset()
  withr::defer(reset())

  for (fn in c("gen_network_edges", "generate_phenotype_correlations")) {
    version <- "v1"
    reset()
    runs <- 0L
    counted <- base::get(fn)
    body(counted) <- quote({
      runs <<- runs + 1L
      runs
    })
    environment(counted) <- environment()
    cached <- memoise::memoise(counted)
    cached()
    cached()
    expect_equal(runs, 1L, info = fn)
    version <- "v2"
    # The public path may lag by its short age limit, not by the cache lifetime.
    if (length(ls(.clustering_source_data_version_cache))) {
      .clustering_source_data_version_cache$cached_at <- Sys.time() - 61
    }
    cached()
    expect_equal(runs, 2L, info = fn)
  }
})

test_that("a failed version read never repeats a cache key", {
  source_api_file("functions/analysis-cache-fingerprint.R", local = FALSE, envir = globalenv())
  local_global("analysis_snapshot_source_data_version", function(conn = NULL) stop("down"), environment())
  a <- analysis_data_cache_version()
  Sys.sleep(0.01)
  expect_false(identical(a, analysis_data_cache_version()))
})
