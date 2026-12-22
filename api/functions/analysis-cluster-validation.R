# functions/analysis-cluster-validation.R
#
# Membership-only cluster validation. Worker/heavy-path only — never on a public
# request. Deterministic, hand-rolled (no `fpc`).
#
# Resampling scheme: SUBSAMPLING WITHOUT REPLACEMENT (Hennig clusterboot
# "subset" method), not a with-replacement bootstrap. A with-replacement
# bootstrap is ill-defined for a graph (igraph has no duplicate nodes) and for
# the MCA row matrix (duplicate rows distort inertia). Each resample draws a
# fraction `subsample_fraction` (default 0.8) of nodes/entities without
# replacement, reclusters, and takes the per-reference-cluster max-Jaccard
# recovery. `n_resamples_effective` records resamples that yielded >=1 cluster.
#
# Modularity scope: reported on the FULL optimized Leiden partition (the
# quantity the objective maximizes), labeled modularity_scope =
# "full_partition". The per-cluster bootstrap-Jaccard is separately scoped to the
# stored visible top-level clusters (partition_scope = "visible_top_level").
#
# Hennig interpretation bands (metric documentation, not gates): mean Jaccard
# <=0.5 "dissolved"; 0.6-0.75 "pattern but membership doubtful"; >=0.75
# "valid/stable"; >=0.85 "highly stable".

# Mean over the non-NA recoveries; NA_real_ when a cluster was never testable in
# any resample (avoids NaN from mean(<all-NA>, na.rm = TRUE)).
jaccard_mean_non_na <- function(v) {
  v <- v[!is.na(v)]
  if (length(v)) mean(v) else NA_real_
}

#' Best Jaccard overlap of each reference cluster with any bootstrap cluster.
#'
#' Counts all overlaps of one reference cluster in a single pass over the bootstrap
#' members. The bootstrap partition of a graph with many isolated genes has hundreds
#' of one-gene clusters, so comparing the sets pairwise is slow.
#'
#' @param reference_members named list of member ids.
#' @param bootstrap_clusters list of member ids from one resample.
#' @param present_ids ids that were drawn into the resample.
#' @return numeric, one value per reference cluster; NA_real_ when none of its members
#'   were drawn (the resample then does not count for that cluster).
cluster_max_jaccard <- function(reference_members, bootstrap_clusters, present_ids) {
  bootstrap_clusters <- lapply(bootstrap_clusters, unique)
  n_boot <- length(bootstrap_clusters)
  boot_size <- lengths(bootstrap_clusters)
  boot_ids <- unlist(bootstrap_clusters, use.names = FALSE)
  boot_label <- rep.int(seq_len(n_boot), boot_size)
  vapply(reference_members, function(ref) {
    ref <- intersect(ref, present_ids)
    if (length(ref) == 0L || n_boot == 0L) return(NA_real_)
    overlap <- tabulate(boot_label[boot_ids %in% ref], nbins = n_boot)
    max(overlap / (length(ref) + boot_size - overlap))
  }, numeric(1))
}

# One weighted+converged Leiden membership (shared by reference + each resample).
.leiden_membership <- function(g, resolution, seed) {
  set.seed(seed)
  igraph::cluster_leiden(
    g, objective_function = "modularity",
    weights = igraph::E(g)$combined_score,
    resolution_parameter = resolution, beta = 0.01, n_iterations = -1
  )$membership
}

validate_functional_clusters <- function(hgnc_list, score_threshold = 400, resolution = 1.0,
                                          n_resamples = 100, min_size = 10,
                                          subsample_fraction = 0.8, seed = 42) {
  subgraph  <- build_string_subgraph(hgnc_list, score_threshold)     # shared refactored helper
  all_nodes <- igraph::V(subgraph)$name
  weight_channel <- attr(subgraph, "weight_channel")
  if (is.null(weight_channel)) weight_channel <- "combined_score"

  # FULL optimized Leiden partition = the quantity the objective maximizes; report ITS modularity.
  full_membership <- .leiden_membership(subgraph, resolution, seed)
  modularity <- igraph::modularity(subgraph, full_membership,
                                   weights = igraph::E(subgraph)$combined_score)

  # #510 channel sensitivity: how much does Q change if text-mining is included?
  # Off by default (an extra full STRINGdb combined build); flip the env to report it.
  modularity_combined <- NA_real_
  if (identical(weight_channel, "experimental_database") &&
      identical(tolower(Sys.getenv("ANALYSIS_REPORT_COMBINED_SENSITIVITY", "false")), "true")) {
    modularity_combined <- tryCatch({
      cs <- build_string_subgraph(hgnc_list, score_threshold, channel = "combined")
      cs_lcc <- igraph::largest_component(cs)
      igraph::modularity(cs_lcc, .leiden_membership(cs_lcc, resolution, seed),
                         weights = igraph::E(cs_lcc)$combined_score)
    }, error = function(e) NA_real_)
  }

  # --- #510: giant-component structure + degree-preserving modularity null ---
  # A raw Q is not a significance statement (Leiden maximizes exactly Q, and even
  # degree-matched random graphs reach Q ~ 0.3-0.5; Guimera et al. 2004). Report a
  # modularity z-score vs a degree-preserving configuration-model null, computed on
  # the largest connected component so disconnected fragments (each a trivial
  # "perfect community") do not inflate the benchmark. Disconnected-component counts
  # are recorded so a "modular only because it shattered" signature is visible.
  n_null <- as.integer(Sys.getenv("ANALYSIS_MODULARITY_NULL_N", "200"))
  comp <- igraph::components(subgraph)
  lcc  <- igraph::largest_component(subgraph)
  giant_component <- list(
    n_nodes = igraph::vcount(lcc), n_edges = igraph::ecount(lcc),
    n_isolates = sum(igraph::degree(subgraph) == 0L),
    n_components = comp$no,
    node_retention = igraph::vcount(lcc) / max(1L, igraph::vcount(subgraph)),
    edge_retention = igraph::ecount(lcc) / max(1L, igraph::ecount(subgraph))
  )
  lcc_membership <- .leiden_membership(lcc, resolution, seed)
  # Guimera/Sales-Pardo/Amaral (2004) configuration-model benchmark: each null
  # replicate RE-DETECTS communities with the identical seeded Leiden, so Q_null is
  # the re-optimized modularity a degree-matched random graph reaches (~0.3-0.5),
  # not the near-zero Q of the observed labels stranded on a rewired topology.
  # Without this the z-score only tests "is Q distinguishable from 0" and is
  # inflated by orders of magnitude.
  mod_null <- modularity_null_zscore(
    lcc, lcc_membership, weights = igraph::E(lcc)$combined_score,
    n_null = n_null, seed = seed, resolution = resolution,
    recluster = function(gg, ww) {
      igraph::cluster_leiden(
        gg, objective_function = "modularity", weights = ww,
        resolution_parameter = resolution, beta = 0.01, n_iterations = -1
      )$membership
    }
  )
  # Representation-agnostic continuum-vs-modular signal: dip test of unimodality on
  # the distribution of pairwise WEIGHTED shortest-path distances over an LCC
  # sample. Edge distance = 1 - combined_score/1000 (higher STRING confidence ->
  # shorter) is a continuous metric, so the dip is not an artifact of the handful
  # of distinct integer hop counts (Hartigan's dip assumes a continuous sample).
  # Pairwise distances remain mutually dependent, so dip_p corroborates rather than
  # strictly tests.
  set.seed(seed)
  lcc_nodes <- igraph::V(lcc)$name
  dip_sample <- if (length(lcc_nodes) > 500L) sample(lcc_nodes, 500L) else lcc_nodes
  edge_dist <- pmax(1 - igraph::E(lcc)$combined_score / 1000, .Machine$double.eps)
  spd <- igraph::distances(lcc, v = dip_sample, to = dip_sample, weights = edge_dist)
  spd <- spd[upper.tri(spd)]
  dip <- dip_unimodality(spd[is.finite(spd)])

  # VISIBLE top-level reference = full partition restricted to clusters >= min_size (for Jaccard).
  # Key each reference cluster by its ORIGINAL split position (1..N), matching
  # gen_string_clust_obj's row_number()-derived `cluster`, so per-cluster metrics
  # join onto the correct stored clusters even when min_size drops earlier
  # clusters (which leaves gaps in the numbering — seq_along() would desync them).
  parts       <- split(all_nodes, full_membership)
  visible_idx <- which(vapply(parts, length, integer(1)) >= min_size)
  ref_members <- stats::setNames(parts[visible_idx], as.character(visible_idx))
  n_clusters  <- length(ref_members)
  n_dropped   <- length(parts) - n_clusters

  # Subsample WITHOUT replacement (Hennig clusterboot "subset" method) — well-defined estimand,
  # no graph-duplicate-node problem. f = subsample_fraction of the node set per resample.
  m <- max(2L, floor(subsample_fraction * length(all_nodes)))
  per_cluster_acc <- stats::setNames(rep(list(numeric(0)), n_clusters), names(ref_members))
  n_eff <- 0L
  for (b in seq_len(n_resamples)) {
    set.seed(seed + b)
    sampled <- sample(all_nodes, m, replace = FALSE)
    sub_b   <- igraph::induced_subgraph(subgraph, which(all_nodes %in% sampled))
    boot_clusters <- split(igraph::V(sub_b)$name, .leiden_membership(sub_b, resolution, seed + b))
    if (!length(boot_clusters)) next
    n_eff <- n_eff + 1L
    jac <- cluster_max_jaccard(ref_members, boot_clusters, sampled)
    for (k in names(ref_members)) per_cluster_acc[[k]] <- c(per_cluster_acc[[k]], jac[[k]])
  }

  per_cluster <- dplyr::tibble(
    cluster_id = names(ref_members),
    # Mean/count over resamples where the cluster was actually testable (had >=1
    # reference member present in the subsample). NA recoveries are excluded so
    # jaccard_n_resamples reflects effective coverage, not the raw resample count.
    jaccard_mean = vapply(per_cluster_acc, jaccard_mean_non_na, numeric(1)),
    jaccard_n_resamples = vapply(per_cluster_acc, function(v) sum(!is.na(v)), integer(1)),
    bootstrap_seed = seed
  )
  list(
    per_cluster = per_cluster,
    # #514: the reference partition members (STRING node ids) keyed by cluster_id, so
    # the snapshot coherence gate can prove the served membership describes the SAME
    # partition the validation scored — not merely the same cluster-id labels.
    reference_members = lapply(ref_members, as.character),
    partition = list(
      validation_schema_version = "2.0",
      algorithm = "leiden", weighted = TRUE, n_iterations = -1L,
      resolution_parameter = resolution,
      modularity = modularity, modularity_scope = "full_partition",
      # The z-score/null/giant-component below are computed on the LARGEST
      # CONNECTED COMPONENT; `modularity_lcc` is that LCC Q_obs so a consumer can
      # reconcile the z with a modularity value (the headline `modularity` above is
      # the full-partition Q, which differs when isolates/fragments are present).
      modularity_lcc = mod_null$q_obs,
      weight_channel = weight_channel,
      modularity_combined_score = modularity_combined,
      modularity_z = mod_null$z, modularity_p_empirical = mod_null$p_empirical,
      modularity_null_mean = mod_null$q_null_mean, modularity_null_sd = mod_null$q_null_sd,
      null_model = mod_null$null_model, n_null = mod_null$n_null,
      giant_component = giant_component,
      dip_statistic = dip$dip_statistic, dip_p = dip$p_value,
      dip_interpretation = dip$interpretation, dip_scope = "weighted_shortest_path_sample",
      separation_z = mod_null$z,
      n_clusters = n_clusters, n_dropped_below_min_size = n_dropped,
      partition_scope = "visible_top_level",
      resampling_scheme = "subsample", subsample_fraction = subsample_fraction,
      n_resamples = n_resamples, n_resamples_effective = n_eff
    )
  )
}

# Served next to the phenotype z values so the numbers never travel without their reading.
PHENOTYPE_NULL_MODEL_NOTE <- paste(
  "silhouette_z, separation_z, shared_modularity_z and silhouette_p_empirical compare the",
  "fitted labels with shuffled labels or a rewired graph, without re-clustering. High values",
  "are expected even for data without clusters, so they are not evidence of structure and are",
  "not comparable with the functional modularity_z. Use mean_silhouette and",
  "silhouette_interpretation instead."
)

# Self-contained: recomputes the reference partition AND the MCA coords from wide_phenotypes_df
# (deterministic, set.seed(42)) — so gen_mca_clust_obj's return shape is never touched.
validate_phenotype_clusters <- function(wide_phenotypes_df, quali_sup_var = 1:1,
                                         quanti_sup_var = 2:4, min_size = 10,
                                         n_resamples = 100, subsample_fraction = 0.8, seed = 42) {
  ref <- gen_mca_clust_obj(wide_phenotypes_df, min_size = min_size,
                           quali_sup_var = quali_sup_var, quanti_sup_var = quanti_sup_var,
                           cutpoint = -1)                                   # tibble (Task 2)
  ref_members <- stats::setNames(
    lapply(ref$identifiers, function(d) as.character(d$entity_id)),
    as.character(ref$cluster)
  )
  n_clusters <- length(ref_members)
  # The actual HCPC nb.clust (data-driven k, before min_size dropping). Equals
  # n_clusters when nothing is dropped (the production case). The curve anchors here.
  data_driven_k <- attr(ref, "data_driven_k")
  if (is.null(data_driven_k)) data_driven_k <- n_clusters

  # Entity IDs may live in an `entity_id` column or (the production matrix from
  # generate_phenotype_cluster_input()) in the rownames — support both so the
  # validator keys entities the same way gen_mca_clust_obj does.
  entity_ids <- if (!is.null(wide_phenotypes_df$entity_id)) {
    as.character(wide_phenotypes_df$entity_id)
  } else {
    as.character(rownames(wide_phenotypes_df))
  }

  set.seed(42)
  mca <- phenotype_mca_fit(wide_phenotypes_df, quali_sup_var = quali_sup_var,
                           quanti_sup_var = quanti_sup_var, ncp = 8L)
  coords <- mca$ind$coord
  rownames(coords) <- entity_ids

  # #508 provenance: the active/excluded HPO term set (attached by
  # generate_phenotype_cluster_input) + the Greenacre 1/Q ncp diagnostic. ncp stays
  # at the empirically-stable denoising value of 8 for the actual clustering; the
  # 1/Q recommendation and adjusted inertia are reported for transparency.
  mca_prov <- attr(wide_phenotypes_df, "mca_provenance")
  q_active <- ncol(wide_phenotypes_df) - length(quali_sup_var) - length(quanti_sup_var)
  # The diagnostic needs EVERY eigenvalue above 1/Q; phenotype_mca_fit() always returns
  # the complete spectrum (newer FactoMineR releases truncate `eig` when asked for a
  # small ncp directly).
  ncp_diag <- if (exists("phenotype_mca_ncp", mode = "function")) {
    tryCatch(phenotype_mca_ncp(mca$eig[, "eigenvalue"], q_active),
             error = function(e) NULL)
  } else {
    NULL
  }

  # #679: optimisation landscape + selector curve of the reference partition (carried
  # as an attribute by gen_mca_clust_obj).
  cons <- attr(ref, "consolidation")
  k_ward_curve <- if (!is.null(cons$k_ward_ratio_curve)) {
    as.list(round(cons$k_ward_ratio_curve, 4))
  } else {
    NULL
  }
  landscape <- if (is.null(cons)) {
    NULL
  } else {
    cons[setdiff(names(cons), c("k_ward_ratio_curve", "k_selection"))]
  }

  ent_to_cluster <- stats::setNames(rep(names(ref_members), lengths(ref_members)), unlist(ref_members))
  keep       <- rownames(coords) %in% names(ent_to_cluster)                 # retained (assigned) entities only
  n_assigned <- sum(keep)
  n_dropped  <- nrow(coords) - n_assigned                                   # dropped = unassigned (sub-min_size)
  memb_int   <- as.integer(factor(ent_to_cluster[rownames(coords)[keep]]))

  sil_mean   <- NA_real_
  sil_status <- "ok"
  k_curve    <- NULL
  k_decision <- NULL
  sil_band   <- NA_character_
  sil_z <- NA_real_
  sil_p <- NA_real_
  dip_stat <- NA_real_
  dip_p <- NA_real_
  dip_interp <- NA_character_
  shared_mod_z <- NA_real_
  per_sil  <- stats::setNames(rep(NA_real_, n_clusters), names(ref_members))
  if (n_clusters < 2 || length(unique(memb_int)) < 2) {
    sil_status <- "undefined_lt2_clusters"                                  # silhouette undefined; NA with reason
  } else {
    coords_keep <- coords[keep, , drop = FALSE]
    d <- stats::dist(coords_keep)                                           # assigned entities only
    sil <- cluster::silhouette(memb_int, d)
    sil_mean <- mean(sil[, "sil_width"])
    # Look the means up by cluster id: `ref_members` is ordered by first appearance in
    # the input, so its position says nothing about the label.
    agg <- tapply(sil[, "sil_width"], ent_to_cluster[rownames(coords_keep)], mean)
    per_sil <- stats::setNames(as.numeric(agg[names(ref_members)]), names(ref_members))

    # #509: k-selection curves computed on the SAME procedure that produced the
    # reported labels (not a plain Ward cut). Re-run phenotype_cluster_members on the
    # reference coordinates forcing each k (identical Ward tree + multi-start
    # consolidation, #679), restrict each partition to the assigned entities, and score
    # silhouette on the MCA-coord distance -> by construction k_selection_curve[k] at
    # the reported k equals mean_silhouette.
    # k_decision_curve reports the relative within-cluster inertia loss of those
    # per-k CONSOLIDATED re-runs -- a post-hoc diagnostic, not the selector: each k is
    # an independent consolidated k-means (not a nested cut), so it is not guaranteed
    # monotone. The quantity k is actually chosen by is W(k)/W(k-1) on the Ward tree,
    # served separately as k_ward_ratio_curve.
    within_inertia <- function(cm, lab) {
      sum(vapply(split(seq_len(nrow(cm)), lab), function(idx) {
        if (length(idx) < 2L) return(0)
        blk <- cm[idx, , drop = FALSE]
        ctr <- colMeans(blk)
        sum((blk - matrix(ctr, nrow(blk), ncol(blk), byrow = TRUE))^2)
      }, numeric(1)))
    }
    # Candidate k grid = 2..10 plus the actual data-driven k (so the curve always
    # contains an anchor point that reproduces the reported partition), capped by N.
    ks <- sort(unique(c(2:min(10L, n_assigned - 1L),
                        as.integer(data_driven_k))))
    ks <- ks[ks >= 2L & ks <= (n_assigned - 1L)]
    keep_names <- rownames(coords)[keep]
    per_k <- lapply(ks, function(k) {
      members_k <- tryCatch(
        phenotype_cluster_members(mca$ind$coord, k = k, min_size = min_size),
        error = function(e) NULL
      )
      if (length(members_k) == 0L) return(list(sil = NA_real_, w = NA_real_))
      e2c   <- stats::setNames(rep(names(members_k), lengths(members_k)), unlist(members_k))
      ids_k <- intersect(keep_names, names(e2c))
      if (length(ids_k) < 3L || length(unique(e2c[ids_k])) < 2L) {
        return(list(sil = NA_real_, w = NA_real_))
      }
      lab <- as.integer(factor(e2c[ids_k]))
      ck  <- coords[ids_k, , drop = FALSE]
      list(sil = mean(cluster::silhouette(lab, stats::dist(ck))[, "sil_width"]),
           w = within_inertia(ck, lab))
    })
    k_curve <- stats::setNames(lapply(per_k, function(x) x$sil), as.character(ks))
    w_vals  <- vapply(per_k, function(x) x$w, numeric(1))
    # relative within-cluster inertia loss across the per-k re-runs (an inertia
    # diagnostic, not HCPC's between-cluster-gain selector); can be negative because
    # the per-k consolidated partitions are independent, not nested.
    rel_loss <- c(NA_real_, utils::head(w_vals, -1) / utils::tail(w_vals, -1) - 1)
    k_decision <- stats::setNames(as.list(round(rel_loss, 4)), as.character(ks))

    sil_band <- if (sil_mean <= 0.25) "no_substantial_structure_continuum"
                else if (sil_mean <= 0.5) "weak_structure"
                else if (sil_mean <= 0.7) "reasonable_structure" else "strong_structure"

    # #511: silhouette against shuffled labels, and modularity of the same fixed labels
    # on a mutual-kNN graph of the MCA coords. Neither null re-clusters, so both only
    # describe the labels: they are high even without real clusters and are NOT
    # comparable with the functional modularity z (see analysis-null-models.R). The dip
    # test on the distance vector is the representation-agnostic structure signal.
    sil_null_n <- as.integer(Sys.getenv("ANALYSIS_SILHOUETTE_NULL_N", "1000"))
    mod_null_n <- as.integer(Sys.getenv("ANALYSIS_MODULARITY_NULL_N", "200"))
    knn_k      <- as.integer(Sys.getenv("ANALYSIS_PHENOTYPE_KNN_K", "15"))
    sz <- silhouette_null_zscore(coords_keep, memb_int, n_null = sil_null_n, seed = seed)
    sil_z <- sz$z
    sil_p <- sz$p_empirical
    dp <- dip_unimodality(as.vector(d))
    dip_stat <- dp$dip_statistic
    dip_p <- dp$p_value
    dip_interp <- dp$interpretation
    rownames(coords_keep) <- keep_names
    kg <- tryCatch(knn_similarity_graph(coords_keep, k = knn_k), error = function(e) NULL)
    if (!is.null(kg) && igraph::ecount(kg) > 0L) {
      smz <- tryCatch(
        modularity_null_zscore(kg, memb_int, weights = igraph::E(kg)$weight,
                               n_null = mod_null_n, seed = seed),
        error = function(e) list(z = NA_real_)
      )
      shared_mod_z <- smz$z
    }
  }

  # Subsample entities WITHOUT replacement; refit MCA + clustering; max-Jaccard per visible cluster.
  per_cluster_acc <- stats::setNames(rep(list(numeric(0)), n_clusters), names(ref_members))
  all_entities <- entity_ids
  m <- max(2L, floor(subsample_fraction * length(all_entities)))
  n_eff <- 0L
  for (b in seq_len(n_resamples)) {
    set.seed(seed + b)
    sampled <- sample(all_entities, m, replace = FALSE)
    df_b <- wide_phenotypes_df[match(sampled, all_entities), , drop = FALSE]
    boot_members <- tryCatch(
      {
        mca_b <- phenotype_mca_fit(df_b, quali_sup_var = quali_sup_var,
                                   quanti_sup_var = quanti_sup_var, ncp = 8L)
        phenotype_cluster_members(mca_b$ind$coord, min_size = min_size)
      },
      error = function(e) NULL
    )
    if (length(boot_members) == 0L) next
    n_eff <- n_eff + 1L
    jac <- cluster_max_jaccard(ref_members, boot_members, sampled)
    for (k in names(ref_members)) per_cluster_acc[[k]] <- c(per_cluster_acc[[k]], jac[[k]])
  }

  per_cluster <- dplyr::tibble(
    cluster_id = names(ref_members),
    # Mean/count over resamples where the cluster was actually testable (had >=1
    # reference member present in the subsample); NA recoveries are excluded.
    jaccard_mean = vapply(per_cluster_acc, jaccard_mean_non_na, numeric(1)),
    jaccard_n_resamples = vapply(per_cluster_acc, function(v) sum(!is.na(v)), integer(1)),
    bootstrap_seed = seed,
    silhouette_mean = per_sil
  )

  # #582: additive positive-only missingness sensitivity. Best-effort + env-gated, mirroring
  # the ncp_diag/kg patterns; a failure degrades to a diagnostic field, never fails the
  # refresh. ref_members is keyed cluster_id -> entity_id char vecs (exactly what the
  # orchestrator expects); wide_phenotypes_df is the encoded active matrix (present cells =
  # recorded present). Lives in partition_validation, which the builder excludes from
  # payload_hash, so no cluster_hash churn (#514 additivity lever).
  missingness <- if (identical(tolower(Sys.getenv(
        "ANALYSIS_PHENOTYPE_MISSINGNESS_SENSITIVITY", "true")), "true") &&
      exists("phenotype_missingness_sensitivity", mode = "function")) {
    tryCatch(
      phenotype_missingness_sensitivity(wide_phenotypes_df, ref_members,
                                        quali_sup_var = quali_sup_var,
                                        quanti_sup_var = quanti_sup_var),
      error = function(e) list(status = "error", message = conditionMessage(e))
    )
  } else {
    list(status = "skipped")
  }

  list(
    per_cluster = per_cluster,
    # #514: reference partition members (entity ids) keyed by cluster_id for the
    # snapshot coherence gate (same-partition proof, not just same labels).
    reference_members = lapply(ref_members, as.character),
    partition = list(
      validation_schema_version = "2.1",
      algorithm = "mca_hcpc", k = n_clusters, k_selected = as.integer(data_driven_k),
      hcpc_nb_clust = as.integer(data_driven_k),
      # Full Ward tree + k-means consolidation (#509). `hcpc_kk` is a frozen
      # compatibility value: the application-owned procedure has no pre-partitioning.
      hcpc_kk = "Inf", consolidation = TRUE,
      # #679: application-owned k rule + multi-start consolidation. The selector curve
      # is the quantity k was actually chosen by (W(k)/W(k-1) on the Ward tree); the
      # landscape says how contested the released optimum was. Additive diagnostics.
      procedure_version = if (exists("PHENOTYPE_PROCEDURE_VERSION")) PHENOTYPE_PROCEDURE_VERSION else NA_character_,
      k_rule = "ward_within_inertia_ratio_min",
      k_ward_ratio_curve = k_ward_curve,
      # How contested k itself was: the runner-up k and the ratio margin. Multi-start
      # stabilises the partition AT a given k; a near-zero margin is the remaining way a
      # small input change can re-split the entities.
      k_selection = cons$k_selection,
      consolidation_landscape = landscape,
      factominer_version = tryCatch(as.character(utils::packageVersion("FactoMineR")),
                                    error = function(e) NA_character_),
      active_feature_set = mca_prov,
      ncp_used = 8L,
      ncp_recommended_1overq = if (!is.null(ncp_diag)) ncp_diag$ncp else NA_integer_,
      adjusted_inertia = if (!is.null(ncp_diag)) ncp_diag$adjusted_inertia else NA_real_,
      # Legacy label kept for existing consumers; `k_rule` above is the precise name.
      k_selection_metric = "hcpc_relative_inertia_loss",
      k_selection_curve = k_curve, k_decision_curve = k_decision,
      mean_silhouette = sil_mean, silhouette_status = sil_status,
      silhouette_interpretation = sil_band,
      silhouette_z = sil_z, silhouette_p_empirical = sil_p, null_model = "label_permutation",
      null_model_note = PHENOTYPE_NULL_MODEL_NOTE,
      shared_modularity_z = shared_mod_z, separation_z = sil_z,
      dip_statistic = dip_stat, dip_p = dip_p, dip_interpretation = dip_interp,
      dip_scope = "mca_coord_distance",
      n_clusters = n_clusters, n_entities_assigned = n_assigned, n_entities_dropped = n_dropped,
      partition_scope = "visible_top_level",
      resampling_scheme = "subsample", subsample_fraction = subsample_fraction,
      n_resamples = n_resamples, n_resamples_effective = n_eff,
      # #582: additive positive-only missingness sensitivity (excluded from payload_hash).
      missingness_sensitivity = missingness
    )
  )
}
