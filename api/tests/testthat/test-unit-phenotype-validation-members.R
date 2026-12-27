# The validator refits the phenotype clustering on every k and every resample. It uses
# the labels-only path; these tests pin that path to the served procedure.

member_ids <- function(clusters) {
  stats::setNames(
    lapply(clusters$identifiers, function(d) as.character(d$entity_id)),
    as.character(clusters$cluster)
  )
}

test_that("phenotype_cluster_members gives the memberships gen_mca_clust_obj serves", {
  skip_if_not_installed("FactoMineR")
  local_phenotype_clustering_runtime()
  withr::local_envvar(ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS = "10")
  mat <- phenotype_synthetic_matrix(n = 220L)
  coords_of <- function(df) phenotype_mca_fit(df, quali_sup_var = 1:1, quanti_sup_var = 2:4, ncp = 8L)$ind$coord

  for (k in c(-1L, 2L, 4L, 6L)) {
    expect_identical(
      phenotype_cluster_members(coords_of(mat), k = k, min_size = 10),
      member_ids(gen_mca_clust_obj(mat, min_size = 10, cutpoint = k)),
      info = paste("k =", k)
    )
  }
  for (seed in 1:3) {
    set.seed(seed)
    sub <- mat[sample(nrow(mat), 176L), ]
    expect_identical(
      phenotype_cluster_members(coords_of(sub), min_size = 10),
      member_ids(gen_mca_clust_obj(sub, min_size = 10, cutpoint = -1)),
      info = paste("resample", seed)
    )
  }
})

test_that("skipping the landscape does not change the labels", {
  local_phenotype_clustering_runtime()
  set.seed(3)
  coords <- matrix(rnorm(300), ncol = 3, dimnames = list(1:100, NULL))
  config <- phenotype_consolidation_config()
  with_landscape <- phenotype_cluster_coords(coords, config = config)
  without <- phenotype_cluster_coords(coords, config = config, landscape = FALSE)
  expect_null(without$landscape)
  keep <- setdiff(names(with_landscape), "landscape")
  expect_identical(without[keep], with_landscape[keep])
})

test_that("validation writes no cluster identities to the database", {
  skip_if_not_installed("FactoMineR")
  local_phenotype_clustering_runtime(validation = TRUE)
  withr::local_envvar(
    ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS = "5", ANALYSIS_SILHOUETTE_NULL_N = "20",
    ANALYSIS_MODULARITY_NULL_N = "5", ANALYSIS_PHENOTYPE_MISSINGNESS_SENSITIVITY = "false"
  )
  hash_calls <- 0L
  assign("post_db_hash", function(...) {
    hash_calls <<- hash_calls + 1L
    list(links = list(hash = "test-stub"))
  }, envir = globalenv())
  mat <- phenotype_synthetic_matrix(n = 160L)
  val <- validate_phenotype_clusters(mat, n_resamples = 3L)
  expect_equal(val$partition$n_resamples_effective, 3L)
  # Only the reference partition goes through the served procedure, one call per cluster.
  expect_lte(hash_calls, 6L)
})

test_that("per-cluster silhouettes belong to the cluster they are reported for", {
  skip_if_not_installed("FactoMineR")
  local_phenotype_clustering_runtime(validation = TRUE)
  withr::local_envvar(
    ANALYSIS_PHENOTYPE_CONSOLIDATION_STARTS = "5", ANALYSIS_SILHOUETTE_NULL_N = "20",
    ANALYSIS_MODULARITY_NULL_N = "5", ANALYSIS_PHENOTYPE_MISSINGNESS_SENSITIVITY = "false"
  )
  mat <- phenotype_synthetic_matrix(n = 260L)
  # Put an entity of the last cluster first: clusters are served in order of first
  # appearance, which must not decide which silhouette they get.
  members <- member_ids(gen_mca_clust_obj(mat, min_size = 10))
  last <- as.character(max(as.integer(names(members))))
  mat <- mat[c(members[[last]], setdiff(rownames(mat), members[[last]])), ]

  val <- validate_phenotype_clusters(mat, n_resamples = 1L)
  members <- member_ids(gen_mca_clust_obj(mat, min_size = 10))
  expect_false(identical(names(members), sort(names(members))))

  coords <- phenotype_mca_fit(mat, quali_sup_var = 1:1, quanti_sup_var = 2:4, ncp = 8L)$ind$coord
  label <- stats::setNames(rep(as.integer(names(members)), lengths(members)), unlist(members))
  ids <- intersect(rownames(coords), names(label))
  sil <- cluster::silhouette(label[ids], stats::dist(coords[ids, ]))
  expected <- tapply(sil[, "sil_width"], sil[, "cluster"], mean)
  got <- stats::setNames(val$per_cluster$silhouette_mean, as.character(val$per_cluster$cluster_id))
  expect_equal(got[names(expected)], stats::setNames(as.numeric(expected), names(expected)))
  expect_match(val$partition$null_model_note, "not evidence of structure")
})
