# tests/testthat/test-unit-analysis-reproducibility.R
#
# #512 round-trip guarantee: the reproducibility bundle must carry enough to
# INDEPENDENTLY recompute the served separation metric. These tests exercise the
# representation-agnostic serializer (`analysis_reproducibility_bundle`) with
# small synthetic payloads (no DB, no STRING, no MCA) so they are fast and
# deterministic.

source_api_file("functions/analysis-reproducibility.R", local = FALSE, envir = globalenv())

# A connected 2-clique graph (4 + 4 nodes + one bridge) with weighted edges, a
# planted two-community membership, and the served modularity computed on it.
build_synthetic_functional_payload <- function() {
  g <- igraph::disjoint_union(igraph::make_full_graph(4), igraph::make_full_graph(4))
  g <- igraph::add_edges(g, c(1, 5)) # bridge so the whole graph is one component
  igraph::V(g)$name <- as.character(seq_len(igraph::vcount(g)))
  set.seed(1)
  igraph::E(g)$combined_score <- round(stats::runif(igraph::ecount(g), 0.4, 0.99), 4)
  memb <- c(rep(1L, 4), rep(2L, 4))
  served <- igraph::modularity(g, memb, weights = igraph::E(g)$combined_score)

  el <- igraph::as_data_frame(g, what = "edges")
  edges <- data.frame(
    source = as.character(el$from),
    target = as.character(el$to),
    combined_score = as.numeric(el$combined_score),
    exp_db_score = as.numeric(el$combined_score),
    stringsAsFactors = FALSE
  )
  membership <- data.frame(
    node = as.character(seq_len(8)),
    cluster = memb,
    stringsAsFactors = FALSE
  )
  list(
    edges = edges,
    membership = membership,
    served_modularity = served,
    params = list(seed = 42L, weight_channel = "combined_score", resolution = 1.0)
  )
}

build_synthetic_phenotype_payload <- function() {
  set.seed(3)
  coords_mat <- rbind(
    matrix(stats::rnorm(60, 0), ncol = 3),
    matrix(stats::rnorm(60, 6), ncol = 3)
  )
  colnames(coords_mat) <- paste0("Dim.", seq_len(ncol(coords_mat)))
  eids <- as.character(seq_len(nrow(coords_mat)))
  memb <- c(rep(1L, 20), rep(2L, 20))
  served_sil <- mean(cluster::silhouette(memb, stats::dist(coords_mat))[, "sil_width"])
  coords <- cbind(
    data.frame(entity_id = eids, stringsAsFactors = FALSE),
    as.data.frame(coords_mat)
  )
  membership <- data.frame(entity_id = eids, cluster = memb, stringsAsFactors = FALSE)
  list(
    coords = coords,
    membership = membership,
    served_silhouette = served_sil,
    params = list(ncp = 3L, kk = "Inf", consolidation = TRUE, seed = 42L)
  )
}

test_that("functional bundle round-trips: recomputed modularity == served", {
  payload <- build_synthetic_functional_payload()
  b <- analysis_reproducibility_bundle("functional", payload)

  expect_true(is.raw(b$bundle_gzip_json))
  expect_equal(b$byte_size, length(b$bundle_gzip_json))
  expect_identical(b$kind, "functional")

  parsed <- analysis_reproducibility_decode(b$bundle_gzip_json)

  # Rebuild the graph purely from the published bundle and recompute modularity.
  g <- igraph::graph_from_data_frame(
    parsed$edges[, c("source", "target")],
    directed = FALSE
  )
  igraph::E(g)$weight <- parsed$edges$combined_score
  g <- igraph::largest_component(g)
  memb <- parsed$membership$cluster[match(
    igraph::V(g)$name,
    as.character(parsed$membership$node)
  )]
  q <- igraph::modularity(g, as.integer(factor(memb)), weights = igraph::E(g)$weight)

  expect_equal(round(q, 3), round(parsed$served_modularity, 3))
  expect_equal(round(parsed$served_modularity, 3), round(payload$served_modularity, 3))
})

test_that("reproducibility_hash is a stable 64-char sha256 over the canonical JSON", {
  payload <- build_synthetic_functional_payload()
  b1 <- analysis_reproducibility_bundle("functional", payload)
  b2 <- analysis_reproducibility_bundle("functional", payload)

  expect_true(grepl("^[0-9a-f]{64}$", b1$reproducibility_hash))
  expect_identical(b1$reproducibility_hash, b2$reproducibility_hash) # deterministic

  # The hash is over the pre-gzip canonical JSON, so it is independent of gzip.
  bundle_obj <- list(
    schema_version = ANALYSIS_REPRODUCIBILITY_SCHEMA_VERSION,
    kind = "functional",
    params = payload$params,
    edges = as.data.frame(payload$edges, stringsAsFactors = FALSE),
    membership = as.data.frame(payload$membership, stringsAsFactors = FALSE),
    served_modularity = as.numeric(payload$served_modularity)
  )
  expected_json <- analysis_reproducibility_canonical_json(bundle_obj)
  expect_identical(
    b1$reproducibility_hash,
    digest::digest(expected_json, algo = "sha256", serialize = FALSE)
  )

  # A changed input changes the hash.
  payload2 <- payload
  payload2$served_modularity <- payload$served_modularity + 0.01
  b3 <- analysis_reproducibility_bundle("functional", payload2)
  expect_false(identical(b1$reproducibility_hash, b3$reproducibility_hash))
})

test_that("gzip blob round-trips back to the identical parsed structure", {
  payload <- build_synthetic_functional_payload()
  b <- analysis_reproducibility_bundle("functional", payload)

  parsed <- analysis_reproducibility_decode(b$bundle_gzip_json)
  expect_identical(nrow(parsed$edges), nrow(payload$edges))
  expect_identical(nrow(parsed$membership), nrow(payload$membership))
  expect_setequal(names(parsed$edges), names(payload$edges))
  expect_equal(sort(parsed$membership$cluster), sort(payload$membership$cluster))

  # DBI blob columns come back as a list-of-raw; decode must accept that too.
  parsed_from_list <- analysis_reproducibility_decode(list(b$bundle_gzip_json))
  expect_equal(round(parsed_from_list$served_modularity, 6), round(payload$served_modularity, 6))
})

test_that("phenotype bundle round-trips: recomputed silhouette == served", {
  payload <- build_synthetic_phenotype_payload()
  b <- analysis_reproducibility_bundle("phenotype", payload)

  expect_identical(b$kind, "phenotype")
  parsed <- analysis_reproducibility_decode(b$bundle_gzip_json)

  dim_cols <- grep("^Dim", names(parsed$coords), value = TRUE)
  coord_mat <- as.matrix(parsed$coords[, dim_cols, drop = FALSE])
  memb <- parsed$membership$cluster[match(
    parsed$coords$entity_id,
    as.character(parsed$membership$entity_id)
  )]
  sil <- mean(cluster::silhouette(as.integer(memb), stats::dist(coord_mat))[, "sil_width"])

  expect_equal(round(sil, 3), round(parsed$served_silhouette, 3))
})

test_that("an unsupported bundle kind is rejected", {
  expect_error(
    analysis_reproducibility_bundle("banana", list()),
    "Unsupported reproducibility bundle kind"
  )
})

test_that("decode rejects a non-raw blob", {
  expect_error(
    analysis_reproducibility_decode("not-a-blob"),
    "not a raw gzip blob"
  )
})

# --------------------------------------------------------------------------- #
# analysis_reproducibility_decode_raw (#573 Task A4): the RAW pre-gzip string.
#
# The release build materializes reproducibility.json from the EXACT pre-gzip
# bytes so its content_sha256 equals the stored reproducibility_hash bit-for-bit.
# Decoding via analysis_reproducibility_decode() (which parses + could be
# re-serialized) could drop the `digits = NA` precision and break that hash;
# decode_raw() returns the verbatim string instead.
# --------------------------------------------------------------------------- #

# analysis_release_sha256() / analysis_release_canonical_bytes() are the pure
# manifest helpers (no DB, no igraph); source them for these tests.
source_api_file("functions/analysis-snapshot-presets.R", local = FALSE, envir = globalenv())
source_api_file("functions/analysis-snapshot-release-manifest.R", local = FALSE, envir = globalenv())

# A functional payload built as PLAIN data (no igraph) so these tests run even
# where the optional {igraph} clustering dep is absent. The serializer only
# needs edges/membership/params/served_modularity — never a live graph.
build_plain_functional_payload <- function(served_modularity = 0.123456789012345) {
  edges <- data.frame(
    source = c("1", "2", "3"),
    target = c("2", "3", "1"),
    combined_score = c(0.987654321098765, 0.5, 0.6543210987654321),
    stringsAsFactors = FALSE
  )
  membership <- data.frame(
    node = c("1", "2", "3"),
    cluster = c(1L, 1L, 2L),
    stringsAsFactors = FALSE
  )
  list(
    edges = edges,
    membership = membership,
    served_modularity = served_modularity,
    params = list(seed = 42L, weight_channel = "combined_score", resolution = 1.0)
  )
}

test_that("decode_raw returns the verbatim pre-gzip string that hashes to reproducibility_hash", {
  # A payload whose served metric carries far more precision than jsonlite's
  # default digits = 4 would keep, so a parse+reserialize path would drift.
  payload <- build_plain_functional_payload()
  enc <- analysis_reproducibility_bundle("functional", payload)

  raw_json <- analysis_reproducibility_decode_raw(enc$bundle_gzip_json)
  expect_type(raw_json, "character")
  expect_length(raw_json, 1L)

  # THE whole point: the raw bytes hash EXACTLY to the stored reproducibility_hash.
  expect_identical(
    analysis_release_sha256(charToRaw(raw_json)),
    enc$reproducibility_hash
  )

  # A DBI blob column comes back as a list-of-raw; decode_raw must accept that too.
  raw_json_from_list <- analysis_reproducibility_decode_raw(list(enc$bundle_gzip_json))
  expect_identical(raw_json_from_list, raw_json)
})

test_that("decode_raw preserves precision the parse-then-reserialize path drops", {
  payload <- build_plain_functional_payload()
  enc <- analysis_reproducibility_bundle("functional", payload)

  raw_hash <- analysis_release_sha256(charToRaw(analysis_reproducibility_decode_raw(enc$bundle_gzip_json)))
  expect_identical(raw_hash, enc$reproducibility_hash)

  # Re-serializing the PARSED bundle at jsonlite's default precision, as the endpoint
  # serializer once did, does not give the hashed bytes back.
  parsed <- analysis_reproducibility_decode(enc$bundle_gzip_json)
  reserialized <- jsonlite::toJSON(parsed, auto_unbox = TRUE, na = "string", null = "null")
  reserialized_hash <- analysis_release_sha256(charToRaw(as.character(reserialized)))
  expect_false(identical(reserialized_hash, enc$reproducibility_hash))
})

test_that("decode_raw rejects a non-raw blob (same guard as decode)", {
  expect_error(
    analysis_reproducibility_decode_raw("not-a-blob"),
    "not a raw gzip blob"
  )
})

test_that("phenotype bundle params record the procedure and the optimum it sits at (#679)", {
  testthat::skip_if_not_installed("FactoMineR")
  local_phenotype_clustering_runtime()
  withr::local_envvar(ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS = "20")

  df <- phenotype_synthetic_matrix(n = 200L)
  clusters <- gen_mca_clust_obj(df, min_size = 10, quali_sup_var = 1:1, quanti_sup_var = 2:4)
  cons <- attr(clusters, "consolidation")
  val <- list(partition = list(
    hcpc_kk = "Inf", consolidation = TRUE, n_clusters = nrow(clusters), n_entities_dropped = 0L,
    mean_silhouette = 0.2, silhouette_z = 10,
    consolidation_landscape = cons[setdiff(names(cons), c("k_ward_ratio_curve", "k_selection"))]
  ))
  payload <- analysis_reproducibility_phenotype_payload(df, clusters, val = val)
  p <- payload$params

  # pre-existing keys keep their types
  expect_identical(p$consolidation, TRUE)
  expect_identical(p$kk, "Inf")
  expect_identical(p$seed, 42L)
  # new: procedure + optimum
  expect_identical(p$procedure_version, PHENOTYPE_PROCEDURE_VERSION)
  expect_identical(p$consolidation_method, "multistart_kmeans")
  expect_identical(p$consolidation_n_starts, 20L)
  expect_identical(p$factominer_version, as.character(utils::packageVersion("FactoMineR")))
  expect_equal(p$within_inertia, cons$chosen$within_inertia, tolerance = 1e-4)
  # ...and says what that inertia is measured over, because `coords` holds only the
  # assigned entities.
  expect_identical(p$within_inertia_scope, "all_input_rows")
  expect_identical(p$n_input_rows, nrow(df))

  # A consumer can verify the optimum from the bundle alone: re-running the procedure
  # on the bundle coordinates reproduces the bundle membership.
  x <- as.matrix(payload$coords[, -1])
  rownames(x) <- payload$coords$entity_id
  refit <- phenotype_cluster_coords(x, k = nrow(clusters))
  served <- stats::setNames(payload$membership$cluster, payload$membership$entity_id)
  expect_equal(adjusted_rand_index(refit$cluster, served[names(refit$cluster)]), 1)
})

# --------------------------------------------------------------------------- #
# The public endpoint, through a real Plumber router
# --------------------------------------------------------------------------- #

local_reproducibility_router <- function(row, env = parent.frame()) {
  force(env)
  stubs <- list(
    analysis_snapshot_public_manifest = function(...) {
      tibble::tibble(snapshot_id = 7L, status_code = "available")
    },
    analysis_snapshot_get_reproducibility = function(snapshot_id, conn = NULL) row
  )
  for (name in names(stubs)) {
    old <- get0(name, envir = globalenv(), inherits = FALSE)
    assign(name, stubs[[name]], envir = globalenv())
    local({
      name <- name
      old <- old
      withr::defer(
        if (is.null(old)) rm(list = name, envir = globalenv()) else assign(name, old, envir = globalenv()),
        envir = env
      )
    })
  }
  plumber::pr() |>
    plumber::pr_get(
      "/reproducibility",
      function(res, format = "envelope") {
        analysis_reproducibility_endpoint("functional_clusters", res, format = format)
      },
      serializer = plumber::serializer_json(na = "string", auto_unbox = TRUE, digits = NA)
    )
}

reproducibility_get <- function(router, query = "") {
  req <- new.env()
  req$REQUEST_METHOD <- "GET"
  req$PATH_INFO <- "/reproducibility"
  req$QUERY_STRING <- query
  req$HTTP_HOST <- "localhost"
  req$rook.input <- list(read_lines = function() "", read = function(...) raw(), rewind = function() NULL)
  router$call(req)
}

as_body_text <- function(body) if (is.raw(body)) rawToChar(body) else as.character(body)

test_that("the endpoint serves the stored bytes, and format=raw hashes to the advertised hash", {
  skip_if_not_installed("plumber")
  payload <- build_plain_functional_payload()
  payload$params$note <- NA_character_
  payload$params$single <- list(1L)
  enc <- analysis_reproducibility_bundle("functional", payload)
  row <- tibble::tibble(
    snapshot_id = 7L, kind = "functional", byte_size = 10L,
    reproducibility_hash = enc$reproducibility_hash, bundle_gzip_json = list(enc$bundle_gzip_json)
  )
  router <- local_reproducibility_router(row)

  raw_res <- reproducibility_get(router, "?format=raw")
  expect_equal(raw_res$status, 200L)
  raw_text <- as_body_text(raw_res$body)
  expect_identical(
    digest::digest(charToRaw(raw_text), algo = "sha256", serialize = FALSE),
    enc$reproducibility_hash
  )
  expect_identical(raw_res$headers[["X-Reproducibility-Hash"]], enc$reproducibility_hash)

  env_res <- reproducibility_get(router)
  env_text <- as_body_text(env_res$body)
  expect_match(env_text, raw_text, fixed = TRUE)
  parsed <- jsonlite::fromJSON(env_text, simplifyVector = FALSE)
  expect_setequal(
    names(parsed), c("reproducibility_hash", "kind", "byte_size", "snapshot_id", "bundle")
  )
  expect_equal(parsed$bundle$served_modularity, 0.123456789012345, tolerance = 1e-15)
  expect_null(parsed$bundle$params$note)
  expect_identical(env_res$headers[["Content-Type"]], "application/json")
})

test_that("the endpoint rejects an unknown format and refuses bytes that do not match their hash", {
  skip_if_not_installed("plumber")
  enc <- analysis_reproducibility_bundle("functional", build_plain_functional_payload())
  row <- tibble::tibble(
    snapshot_id = 7L, kind = "functional", byte_size = 10L,
    reproducibility_hash = strrep("0", 64), bundle_gzip_json = list(enc$bundle_gzip_json)
  )
  router <- local_reproducibility_router(row)
  expect_equal(reproducibility_get(router, "?format=xml")$status, 400L)
  expect_equal(reproducibility_get(router)$status, 500L)
})
