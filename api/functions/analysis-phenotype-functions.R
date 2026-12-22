# functions/analysis-phenotype-functions.R
#### Phenotype and MCA analysis helpers

#' Describe clusters by the variables that characterise them (FactoMineR::catdes).
#'
#' Version-proof wrapper (#679): newer FactoMineR releases added an `html.table`
#' argument and an `n` column to the quantitative tables. The served
#' `quanti_sup_var` shape must not depend on the installed package version, so the
#' quantitative tables are restricted to the six long-standing columns.
#'
#' @param data_clust data frame whose LAST column is the cluster factor.
#' @param row_w row weights of the MCA (`mca$call$row.w.init`).
#' @return list(category = named list of matrices, quanti = named list of matrices)
#' @export
phenotype_catdes <- function(data_clust, row_w = NULL) {
  args <- list(data_clust, ncol(data_clust), proba = 0.05, row.w = row_w)
  if ("html.table" %in% names(formals(FactoMineR::catdes))) args$html.table <- FALSE
  desc <- do.call(FactoMineR::catdes, args)
  quanti_cols <- c("v.test", "Mean in category", "Overall mean", "sd in category",
                   "Overall sd", "p.value")
  quanti <- lapply(desc$quanti, function(tbl) {
    if (is.null(tbl)) return(NULL)
    tbl[, intersect(quanti_cols, colnames(tbl)), drop = FALSE]
  })
  list(category = desc$category, quanti = quanti)
}

#' One catdes table as a tibble with a `variable` column and syntactic names.
#'
#' catdes returns NULL for a cluster with nothing significant at `proba`. A NULL used
#' to become a zero-column tibble and crash `arrange(p.value)`, failing the whole
#' clustering call; it now yields an empty table of the right shape.
#' @param tbl a catdes matrix, or NULL.
#' @param kind "category" or "quanti" (selects the empty shape).
#' @export
phenotype_desc_tibble <- function(tbl, kind = c("category", "quanti")) {
  kind <- match.arg(kind)
  if (is.null(tbl) || NROW(tbl) == 0L) {
    cols <- if (kind == "category") {
      c("Cla.Mod", "Mod.Cla", "Global", "p.value", "v.test")
    } else {
      c("v.test", "Mean.in.category", "Overall.mean", "sd.in.category", "Overall.sd", "p.value")
    }
    empty <- stats::setNames(rep(list(numeric()), length(cols)), cols)
    return(tibble::as_tibble(c(list(variable = character()), empty)))
  }
  tibble::as_tibble(
    tbl, rownames = "variable",
    .name_repair = ~ vctrs::vec_as_names(..., repair = "universal", quiet = TRUE)
  )
}

#' A function clustering entities based on their phenotype annotations
#'
#' @param wide_phenotypes_df data frame of variables to be used for MCA
#' @param min_size number defining the minimal cluster size to return. Clusters
#'   smaller than `min_size` are DROPPED (their entities become unassigned;
#'   they are not merged, to avoid manufacturing a non-data-driven cluster).
#' @param quali_sup_var vector of qualitative supplementary variables
#' @param quanti_sup_var vector of quantitative supplementary variables
#' @param cutpoint number of clusters. Default `-1` selects k from the
#'   data (the k in 3..25 minimising W(k)/W(k-1), the relative within-cluster
#'   inertia). A positive value imposes exactly that many clusters.
#'
#' @return The clusters tibble (with a deterministic `cluster_signature` column)
#' @export
gen_mca_clust_obj <- function(
  wide_phenotypes_df,
  min_size = 10,
  quali_sup_var = 1:1,
  quanti_sup_var = 2:4,
  cutpoint = -1,
  # #514: folded into the memoise key so an MCA-prep / prevalence-band / algorithm
  # change self-invalidates the phenotype disk cache. Call-time default (memoise
  # hashes it); the body ignores it. Self-guarding for minimal envs.
  .cache_fingerprint = if (exists("analysis_cache_fingerprint", mode = "function")) {
    analysis_cache_fingerprint("phenotype")
  } else {
    NULL
  }
) {
  # Caching is handled by the memoise wrapper (gen_mca_clust_obj_mem), backed by a disk
  # cache whose entries expire after 24 hours (bootstrap/init_cache.R).

  # IMPORTANT: Set seed for reproducible clustering results
  # This ensures cluster hashes remain consistent across API calls,
  # which is critical for LLM summary cache matching.
  set.seed(42)

  # Multiple Correspondence Analysis, 8 retained dimensions (captures >70% of the
  # variance for typical phenotype data; cluster assignments are stable between 8 and
  # 15). phenotype_mca_fit() computes the exact full-spectrum SVD and keeps the leading
  # 8 columns -- see its docs for why `ncp = 8` must not be passed to FactoMineR directly.
  mca_phenotypes <- phenotype_mca_fit(wide_phenotypes_df, quali_sup_var = quali_sup_var,
                                      quanti_sup_var = quanti_sup_var, ncp = 8L)

  # Ward tree -> data-driven k -> MULTI-START k-means consolidation, owned by the
  # application (functions/analysis-phenotype-consolidation.R, #679). FactoMineR::HCPC
  # is deliberately NOT used: its consolidation is a single k-means run from the
  # Ward-cut centroids, which on real data converged to the higher-inertia of two
  # optima, and its automatic k rule changed between package releases. The module
  # reproduces HCPC(nb.clust, kk = Inf, consol = TRUE) exactly when the random starts
  # are switched off (test-unit-phenotype-hcpc-parity.R). A positive cutpoint imposes
  # exactly that many clusters; otherwise k minimises W(k)/W(k-1) over 3..25.
  fit <- phenotype_cluster_coords(
    mca_phenotypes$ind$coord,
    k = if (is.numeric(cutpoint) && cutpoint > 0) as.integer(cutpoint) else NULL
  )

  # Log the emergent (data-driven) k and how contested the optimum was. Not part of
  # the tibble return shape so existing callers are unaffected.
  message(sprintf(
    "[phenotype-clustering] k = %d (%s); W/n = %.4f; %d of %d starts in the chosen basin",
    fit$k, fit$k_selected_by, fit$within_inertia,
    fit$landscape$chosen$n_starts_in_basin, fit$landscape$n_starts_total
  ))

  # Cluster descriptions on the consolidated partition (what HCPC's desc.var holds).
  data_clust <- cbind.data.frame(
    mca_phenotypes$call$X,
    clust = factor(fit$cluster[rownames(mca_phenotypes$call$X)], levels = seq_len(fit$k))
  )
  cluster_desc <- phenotype_catdes(data_clust, row_w = mca_phenotypes$call$row.w.init)

  # add entity_id back as column
  data_clust$entity_id <- row.names(data_clust)

  # generate cluster tibble
  # Sort all variable tables by p.value ascending so most significant appear first
  clusters_tibble <- tibble(data_clust) %>%
    # Namespaced: biomaRt's S4 `select` masks dplyr's in the loaded API/worker
    # search path, and a bare call fails with "unable to find an inherited
    # method for function 'select' for signature 'x = \"tbl_df\"'".
    dplyr::select(entity_id, cluster = clust) %>%
    tidyr::nest(.by = c(cluster), .key = "identifiers") %>%
    mutate(hash_filter = purrr::map(identifiers, function(ids) {
      # Pass identifiers tibble with entity_id column (post_db_hash expects named column)
      post_db_hash(tibble::tibble(entity_id = ids$entity_id), "entity_id", "/api/entity")
    })) %>%
    mutate(hash_filter = purrr::map_chr(hash_filter, ~ .x$links$hash)) %>%
    {
      # Guard rowwise operations against empty tibble (defensive check)
      if (nrow(.) > 0) {
        rowwise(.) %>%
          mutate(cluster_size = nrow(identifiers)) %>%
          dplyr::filter(cluster_size >= min_size) %>%
          mutate(quali_inp_var = list(
            phenotype_desc_tibble(cluster_desc$category[[as.character(cluster)]], "category") %>%
              dplyr::filter(!str_detect(variable, "NA")) %>%
              dplyr::filter(!str_detect(variable, "hpo")) %>%
              mutate(variable = str_remove_all(variable, "^.+=|_yes")) %>%
              arrange(p.value)
          )) %>%
          mutate(quali_sup_var = list(
            phenotype_desc_tibble(cluster_desc$category[[as.character(cluster)]], "category") %>%
              dplyr::filter(!str_detect(variable, "NA")) %>%
              dplyr::filter(str_detect(variable, "hpo")) %>%
              mutate(variable = str_remove_all(variable, "^.+=|_yes")) %>%
              arrange(p.value)
          )) %>%
          mutate(quanti_sup_var = list(
            phenotype_desc_tibble(cluster_desc$quanti[[as.character(cluster)]], "quanti") %>%
              arrange(p.value)
          )) %>%
          ungroup()
      } else {
        mutate(., cluster_size = integer(), quali_inp_var = list(), quali_sup_var = list(), quanti_sup_var = list())
      }
    }

  # Deterministic content signature for stable cluster identity. Downstream
  # consumers key cluster identity on `cluster_signature` (the top-5 enriched HPO
  # terms from quali_inp_var, ordered by ascending p.value and tie-broken by the
  # `variable` term id) rather than the positional integer index, so a k change
  # does not silently relabel clusters.
  clusters_tibble <- clusters_tibble %>%
    dplyr::mutate(cluster_signature = vapply(quali_inp_var, function(qv) {
      if (is.null(qv) || nrow(qv) == 0) return(NA_character_)
      ord <- order(qv$p.value, qv$variable) # deterministic; column is `variable`
      terms <- utils::head(qv$variable[ord], 5L)
      paste(terms, collapse = "|")
    }, character(1))) %>%
    dplyr::mutate(cluster_signature_hash = vapply(cluster_signature, function(s) {
      if (is.na(s)) NA_character_ else digest::digest(s, algo = "sha256")
    }, character(1)))

  # Expose the actual k (data-driven, BEFORE min_size dropping) as an attribute so the
  # validator can re-run the exact procedure at that k for the k-selection curve
  # anchor. Kept off the tibble columns so unnest consumers are unaffected. Differs
  # from nrow(clusters_tibble) whenever small clusters are dropped.
  attr(clusters_tibble, "data_driven_k") <- fit$k
  # #679: the optimisation landscape + the selector curve, for the validation block.
  attr(clusters_tibble, "consolidation") <- c(
    fit$landscape,
    list(k_ward_ratio_curve = fit$ratio_curve, k_selection = fit$k_selection,
         k_selected_by = fit$k_selected_by,
         within_inertia = fit$within_inertia, converged = fit$converged)
  )

  # return result
  return(clusters_tibble)
}


analysis_empty_phenotype_correlation <- function() {
  tibble::tibble(
    x = character(),
    x_id = character(),
    y = character(),
    y_id = character(),
    value = numeric()
  )
}


generate_phenotype_cluster_input <- function(categories = c("Definitive")) {
  # #630: the ID-severity term list and the syndromicity counts both come from
  # functions/syndromicity-registry.R. They used to be hardcoded here and in
  # two other places; test-unit-id-term-hardcode-guard.R fails if a copy
  # reappears.

  ndd_entity_view_tbl <- pool %>%
    dplyr::tbl("ndd_entity_view") %>%
    dplyr::collect()

  primary_review_tbl <- pool %>%
    dplyr::tbl("ndd_entity_review") %>%
    dplyr::filter(is_primary == 1, review_approved == 1) %>%
    dplyr::select(entity_id, review_id) %>%
    dplyr::collect()

  phenotype_rows <- pool %>%
    dplyr::tbl("ndd_review_phenotype_connect") %>%
    dplyr::filter(is_active == 1) %>%
    dplyr::collect()

  modifier_rows <- pool %>%
    dplyr::tbl("modifier_list") %>%
    dplyr::collect()

  phenotype_terms <- pool %>%
    dplyr::tbl("phenotype_list") %>%
    dplyr::collect()

  # All in-scope annotations, BEFORE the present-only filter. The supplementary
  # counts are derived from this frame so the classifier can also observe the
  # equivocal (uncertain / variable / rare) rows; only `present` rows become MCA
  # matrix rows, exactly as before.
  scoped <- ndd_entity_view_tbl %>%
    dplyr::left_join(phenotype_rows, by = "entity_id") %>%
    dplyr::inner_join(primary_review_tbl, by = c("entity_id", "review_id")) %>%
    dplyr::left_join(modifier_rows, by = "modifier_id") %>%
    dplyr::left_join(phenotype_terms, by = "phenotype_id") %>%
    dplyr::filter(ndd_phenotype == 1) %>%
    dplyr::filter(category %in% categories)

  supplementary <- syndromicity_supplementary_counts(
    scoped %>%
      dplyr::filter(!is.na(phenotype_id)) %>%
      dplyr::select(entity_id, phenotype_id, modifier_name)
  )

  joined <- scoped %>%
    dplyr::filter(modifier_name == "present") %>%
    dplyr::select(
      entity_id,
      hpo_mode_of_inheritance_term_name,
      phenotype_id,
      HPO_term,
      hgnc_id
    ) %>%
    dplyr::left_join(supplementary, by = "entity_id") %>%
    unique()

  entity_gene_map <- ndd_entity_view_tbl %>%
    dplyr::select(entity_id, hgnc_id, symbol) %>%
    dplyr::distinct()

  if (nrow(joined) == 0L) {
    return(list(matrix = data.frame(), entity_gene_map = entity_gene_map))
  }

  wider <- joined %>%
    dplyr::mutate(present = "yes") %>%
    dplyr::select(-phenotype_id) %>%
    tidyr::pivot_wider(names_from = HPO_term, values_from = present) %>%
    dplyr::group_by(hgnc_id) %>%
    dplyr::mutate(gene_entity_count = dplyr::n()) %>%
    dplyr::ungroup() %>%
    dplyr::relocate(extraneurological_system_count, .after = hpo_mode_of_inheritance_term_name) %>%
    dplyr::relocate(phenotype_id_count, .after = extraneurological_system_count) %>%
    dplyr::relocate(gene_entity_count, .after = phenotype_id_count) %>%
    dplyr::select(-hgnc_id)

  matrix <- wider %>%
    dplyr::select(-entity_id) %>%
    as.data.frame()
  row.names(matrix) <- wider$entity_id

  # #630: gen_mca_clust_obj() and validate_phenotype_clusters() address the
  # supplementary block POSITIONALLY (quali.sup = 1:1, quanti.sup = 2:4). An
  # unchanged column COUNT does not prove an unchanged column ORDER, so assert
  # the names. A silent shift would hand FactoMineR an HPO presence column as a
  # quantitative supplementary variable, or promote a count to an active
  # variable and change the partition.
  phenotype_mca_assert_supplementary_layout(matrix)

  # #508: MCA feature hygiene BEFORE clustering, applied once via the shared
  # phenotype_mca_prep_matrix() helper so the served partition (gen_mca_clust_obj),
  # the validation metrics, AND the interactive async clustering job all consume the
  # identical clean active set. Drops the HPO subtree root (HP:0000118) and any
  # organ-system term outside the prevalence band, and recodes {"yes",NA} presence
  # to explicit {absent,present} factors so absence is a real MCA category.
  active <- phenotype_mca_prep_matrix(
    matrix,
    hpo_lookup = dplyr::select(phenotype_terms, HPO_term, phenotype_id)
  )

  list(matrix = active, entity_gene_map = entity_gene_map,
       mca_provenance = attr(active, "mca_provenance"))
}


generate_phenotype_clusters <- function() {
  if (!exists("gen_mca_clust_obj_mem", mode = "function")) {
    return(tibble::tibble())
  }

  input <- generate_phenotype_cluster_input()
  if (is.null(input$matrix) || nrow(input$matrix) == 0L) {
    return(tibble::tibble())
  }

  phenotype_clusters <- gen_mca_clust_obj_mem(input$matrix)
  if (is.null(phenotype_clusters) || nrow(phenotype_clusters) == 0L) {
    return(phenotype_clusters)
  }

  phenotype_clusters %>%
    tidyr::unnest(identifiers) %>%
    dplyr::mutate(entity_id = as.integer(entity_id)) %>%
    dplyr::left_join(input$entity_gene_map, by = "entity_id") %>%
    tidyr::nest(identifiers = c(entity_id, hgnc_id, symbol))
}


generate_phenotype_correlations <- function(
  filter = "contains(ndd_phenotype_word,Yes),any(category,Definitive)",
  min_abs_correlation = NULL,
  # Reads the annotations itself, so the memoise key needs the data identity. One minute
  # is recent enough for the public endpoint; the snapshot builder skips the cache.
  .data_version = if (exists("analysis_data_cache_version", mode = "function")) {
    analysis_data_cache_version(max_age_seconds = 60)
  } else {
    NULL
  }
) {
  filter <- URLdecode(if (is.null(filter)) "" else filter)
  filter_exprs <- generate_filter_expressions(filter)

  ndd_entity_view_tbl <- pool %>%
    dplyr::tbl("ndd_entity_view") %>%
    dplyr::collect()

  primary_review_tbl <- pool %>%
    dplyr::tbl("ndd_entity_review") %>%
    dplyr::filter(is_primary == 1, review_approved == 1) %>%
    dplyr::select(entity_id, review_id) %>%
    dplyr::collect()

  phenotype_rows <- pool %>%
    dplyr::tbl("ndd_review_phenotype_connect") %>%
    dplyr::filter(is_active == 1) %>%
    dplyr::collect()

  modifier_rows <- pool %>%
    dplyr::tbl("modifier_list") %>%
    dplyr::collect()

  phenotype_list_tbl <- pool %>%
    dplyr::tbl("phenotype_list") %>%
    dplyr::collect()

  entity_phenotype_table <- ndd_entity_view_tbl %>%
    dplyr::inner_join(primary_review_tbl, by = "entity_id") %>%
    dplyr::inner_join(phenotype_rows, by = c("entity_id", "review_id")) %>%
    dplyr::left_join(modifier_rows, by = "modifier_id") %>%
    dplyr::mutate(modifier_phenotype_id = paste0(modifier_id, "-", phenotype_id)) %>%
    dplyr::group_by(dplyr::across(dplyr::all_of(names(ndd_entity_view_tbl)))) %>%
    dplyr::summarise(
      modifier_phenotype_id = paste(sort(unique(modifier_phenotype_id)), collapse = ","),
      .groups = "drop"
    ) %>%
    dplyr::filter(!!!rlang::parse_exprs(filter_exprs))

  sysndd_db_phenotypes <- entity_phenotype_table %>%
    tidyr::separate_rows(modifier_phenotype_id, sep = ",") %>%
    dplyr::mutate(phenotype_id = stringr::str_remove(modifier_phenotype_id, "[1-4]-")) %>%
    dplyr::filter(stringr::str_detect(modifier_phenotype_id, "1-")) %>%
    dplyr::filter(phenotype_id != "HP:0001249") %>%
    dplyr::left_join(phenotype_list_tbl, by = c("phenotype_id")) %>%
    dplyr::filter(!is.na(HPO_term)) %>%
    dplyr::select(entity_id, phenotype_id, HPO_term) %>%
    unique()

  if (nrow(sysndd_db_phenotypes) == 0L) {
    return(analysis_empty_phenotype_correlation())
  }

  sysndd_db_phenotypes_matrix <- sysndd_db_phenotypes %>%
    dplyr::select(-phenotype_id) %>%
    dplyr::mutate(has_HPO_term = 1) %>%
    unique() %>%
    tidyr::pivot_wider(names_from = HPO_term, values_from = has_HPO_term) %>%
    dplyr::mutate(dplyr::across(-entity_id, ~ tidyr::replace_na(.x, 0))) %>%
    dplyr::select(-entity_id)

  if (ncol(sysndd_db_phenotypes_matrix) == 0L) {
    return(analysis_empty_phenotype_correlation())
  }

  sysndd_db_phenotypes_corr <- round(stats::cor(sysndd_db_phenotypes_matrix), 2)
  phenotypes_corr_melted <- reshape2::melt(sysndd_db_phenotypes_corr) %>%
    dplyr::select(x = Var1, y = Var2, value)

  phenotype_list_join <- phenotype_list_tbl %>%
    dplyr::select(phenotype_id, HPO_term)

  phenotypes_corr_melted_ids <- phenotypes_corr_melted %>%
    dplyr::left_join(phenotype_list_join, by = c("x" = "HPO_term")) %>%
    dplyr::select(x, y, value, x_id = phenotype_id) %>%
    dplyr::left_join(phenotype_list_join, by = c("y" = "HPO_term")) %>%
    dplyr::select(x, x_id, y, y_id = phenotype_id, value)

  if (!is.null(min_abs_correlation)) {
    min_abs_correlation <- suppressWarnings(as.numeric(min_abs_correlation))
    if (!is.na(min_abs_correlation)) {
      phenotypes_corr_melted_ids <- phenotypes_corr_melted_ids %>%
        dplyr::filter(abs(value) >= min_abs_correlation)
    }
  }

  phenotypes_corr_melted_ids
}


generate_phenotype_cluster_membership <- function() {
  phenotype_clusters <- generate_phenotype_clusters()
  if (is.null(phenotype_clusters) || nrow(phenotype_clusters) == 0L) {
    return(tibble::tibble(cluster = character(), hgnc_id = character()))
  }

  phenotype_clusters %>%
    dplyr::select(cluster, identifiers) %>%
    tidyr::unnest(identifiers) %>%
    dplyr::mutate(cluster = paste0("pc_", cluster)) %>%
    dplyr::select(cluster, hgnc_id)
}


generate_phenotype_functional_cluster_membership <- function(include_sfari = TRUE) {
  all_clusters <- dplyr::bind_rows(
    generate_functional_cluster_membership(algorithm = "leiden"),
    generate_phenotype_cluster_membership()
  )

  sfari_csv <- "data/sfari_list.2024-01-23.csv.gz"
  if (isTRUE(include_sfari) && file.exists(sfari_csv)) {
    sfari_hgnc_pseudocluster <- readr::read_csv(sfari_csv, show_col_types = FALSE) %>%
      dplyr::mutate(cluster = "sfari") %>%
      dplyr::select(cluster, hgnc_id)

    all_clusters <- dplyr::bind_rows(all_clusters, sfari_hgnc_pseudocluster)
  }

  all_clusters %>%
    dplyr::filter(!is.na(hgnc_id)) %>%
    unique()
}


generate_phenotype_functional_cluster_correlation <- function(include_membership = FALSE,
                                                              include_sfari = TRUE) {
  all_clusters <- generate_phenotype_functional_cluster_membership(include_sfari = include_sfari)

  if (nrow(all_clusters) == 0L) {
    result <- list(
      correlation_matrix = matrix(numeric(), nrow = 0L, ncol = 0L),
      correlation_melted = tibble::tibble(x = character(), y = character(), value = numeric())
    )
    if (isTRUE(include_membership)) result$cluster_membership <- all_clusters
    return(result)
  }

  cluster_matrix <- all_clusters %>%
    dplyr::mutate(has_hgnc_id = dplyr::case_when(!is.na(hgnc_id) ~ 1)) %>%
    unique() %>%
    tidyr::pivot_wider(names_from = cluster, values_from = has_hgnc_id) %>%
    dplyr::mutate(dplyr::across(-hgnc_id, ~ tidyr::replace_na(.x, 0))) %>%
    dplyr::select(-hgnc_id)

  if (ncol(cluster_matrix) == 0L) {
    cluster_matrix_corr <- matrix(numeric(), nrow = 0L, ncol = 0L)
    phenotypes_corr_melted <- tibble::tibble(x = character(), y = character(), value = numeric())
  } else {
    cluster_matrix_corr <- round(stats::cor(cluster_matrix), 2)
    phenotypes_corr_melted <- reshape2::melt(cluster_matrix_corr) %>%
      dplyr::select(x = Var1, y = Var2, value)
  }

  result <- list(
    correlation_matrix = cluster_matrix_corr,
    correlation_melted = phenotypes_corr_melted
  )
  if (isTRUE(include_membership)) result$cluster_membership <- all_clusters
  result
}
