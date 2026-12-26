# tests/testthat/test-integration-mcp-readers.R
#
# Runs the MCP repository SQL against the real mcp_public_* projections. Mocked
# readers cannot show what these tests are about: rows that a LIMIT cuts before
# a filter or a ranking sees them.

for (mcp_reader_file in c(
  "functions/analysis-snapshot-presets.R",
  "functions/mcp-search-repository.R",
  "functions/mcp-repository.R",
  "functions/mcp-analysis-repository.R",
  "services/mcp-service.R",
  "services/mcp-analysis-shaping.R",
  "services/mcp-analysis-service.R"
)) {
  source(file.path(get_api_dir(), mcp_reader_file), local = FALSE)
}

skip_if_missing_mcp_projection_schema <- function(con) {
  if (!all(c("mcp_public_entity", "mcp_public_analysis_correlation") %in% DBI::dbListTables(con))) {
    testthat::skip("MCP projection schema not present in test database")
  }
}

# Send repository queries to the test transaction.
with_mcp_test_reader <- function(code) {
  with_test_db_transaction({
    con <- getOption(".test_db_con")
    skip_if_missing_mcp_projection_schema(con)
    old_query <- get0("db_execute_query", envir = .GlobalEnv, inherits = FALSE)
    assign("db_execute_query", function(sql, params = list(), conn = NULL) {
      if (length(params) == 0L) return(tibble::as_tibble(DBI::dbGetQuery(con, sql)))
      tibble::as_tibble(DBI::dbGetQuery(con, sql, params = unname(params)))
    }, envir = .GlobalEnv)
    withr::defer({
      if (is.null(old_query)) {
        rm("db_execute_query", envir = .GlobalEnv)
      } else {
        assign("db_execute_query", old_query, envir = .GlobalEnv)
      }
    })
    DBI::dbExecute(con, "SET FOREIGN_KEY_CHECKS = 0")
    code(con)
  })
}

seed_mcp_gene <- function(con, hgnc_id, symbol, name) {
  DBI::dbExecute(
    con,
    "INSERT INTO non_alt_loci_set (hgnc_id, symbol, name, status) VALUES (?, ?, ?, 'Approved')",
    params = list(hgnc_id, symbol, name)
  )
}

seed_mcp_snapshot <- function(con, analysis_type, params = list()) {
  normalized <- analysis_snapshot_normalize_params(analysis_type, params)
  DBI::dbExecute(
    con,
    "INSERT INTO analysis_snapshot_manifest
       (analysis_type, parameter_hash, schema_version, data_class, status, public_ready,
        generated_at, activated_at, stale_after, source_data_version, parameters_json,
        input_hash, payload_hash)
     SELECT ?, ?, ?, 'curated_derived_analysis', 'public_ready', 1,
            UTC_TIMESTAMP(), UTC_TIMESTAMP(), UTC_TIMESTAMP() + INTERVAL 1 DAY,
            sv.source_data_version, '{}', REPEAT('0', 64), REPEAT('0', 64)
       FROM mcp_public_analysis_source_version sv",
    params = list(
      normalized$analysis_type, normalized$parameter_hash, ANALYSIS_SNAPSHOT_SCHEMA_VERSION
    )
  )
  DBI::dbGetQuery(con, "SELECT LAST_INSERT_ID() AS id")$id[[1]]
}

seed_mcp_correlations <- function(con, snapshot_id, keys, value_fn, kind) {
  grid <- expand.grid(x = keys, y = keys, stringsAsFactors = FALSE)
  value <- ifelse(grid$x == grid$y, 1, mapply(value_fn, match(grid$x, keys), match(grid$y, keys)))
  DBI::dbExecute(
    con,
    "INSERT INTO analysis_snapshot_correlation
       (snapshot_id, row_rank, correlation_kind, x_key, y_key, value, abs_value)
     VALUES (?, ?, ?, ?, ?, ?, ?)",
    params = list(
      rep(snapshot_id, nrow(grid)), seq_len(nrow(grid)), rep(kind, nrow(grid)),
      grid$x, grid$y, value, abs(value)
    )
  )
}

test_that("search returns the exact gene when its symbol occurs in many other names", {
  with_mcp_test_reader(function(con) {
    DBI::dbExecute(
      con,
      "INSERT INTO non_alt_loci_set (hgnc_id, symbol, name, status)
       WITH RECURSIVE n AS (SELECT 1 AS i UNION ALL SELECT i + 1 FROM n WHERE i < 400)
       SELECT CONCAT('HGNC:80', LPAD(i, 3, '0')), CONCAT('XGARY', i), 'nuclear array part', 'Approved' FROM n"
    )
    seed_mcp_gene(con, "HGNC:99901", "GARY", "test receptor")
    seed_mcp_gene(con, "HGNC:99902", "GARYL", "test receptor like")

    found <- mcp_repo_search("gary", types = "gene", limit = 5L)

    expect_equal(found$id[1:2], c("GARY", "GARYL"))
    expect_equal(found$match_tier[1:2], c("exact_identifier", "prefix"))
  })
})

test_that("search puts candidates with more matching words first and lists a gene once", {
  with_mcp_test_reader(function(con) {
    DBI::dbExecute(
      con,
      "INSERT INTO non_alt_loci_set (hgnc_id, symbol, name, status)
       WITH RECURSIVE n AS (SELECT 1 AS i UNION ALL SELECT i + 1 FROM n WHERE i < 400)
       SELECT CONCAT('HGNC:80', LPAD(i, 3, '0')), CONCAT('AZZ', i), 'quuxase family member', 'Approved' FROM n"
    )
    seed_mcp_gene(con, "HGNC:99901", "ZZTOP", "quuxase binding frobnicator")
    for (alias in c("frobn1", "FROBN2")) {
      DBI::dbExecute(
        con,
        "INSERT INTO hgnc_symbol_lookup (lookup_symbol, hgnc_id, symbol_type) VALUES (?, 'HGNC:99901', 'alias')",
        params = list(alias)
      )
    }

    expect_equal(mcp_repo_search("quuxase frobnicator", types = "gene", limit = 3L)$id[[1]], "ZZTOP")
    expect_equal(mcp_repo_search("frobn", types = "gene", limit = 5L)$id, "ZZTOP")
  })
})

test_that("search and lookups treat LIKE wildcards in the input as text", {
  with_mcp_test_reader(function(con) {
    seed_mcp_gene(con, "HGNC:99901", "PCTA", "contains 7% exactly")
    seed_mcp_gene(con, "HGNC:99902", "PCTB", "contains 7 other")

    expect_equal(mcp_repo_search("7% ex", types = "gene", limit = 5L)$id[[1]], "PCTA")
    expect_false("PCTB" %in% mcp_repo_search("PCT_", types = "gene", limit = 5L)$id)
    expect_equal(mcp_repo_count_entities_by_disease("%"), 0L)
    expect_equal(mcp_repo_count_entities_by_phenotype("%"), 0L)
  })
})

test_that("every search type runs on the real projections", {
  with_mcp_test_reader(function(con) {
    DBI::dbExecute(con, "INSERT INTO phenotype_list (phenotype_id, HPO_term, HPO_term_synonyms)
      VALUES ('HP:9990001', 'Zorbling', 'quuxing'), ('HP:9990002', 'Quuxing late', NULL)")
    DBI::dbExecute(con, "INSERT INTO variation_ontology_list (vario_id, vario_name, definition, is_active)
      VALUES ('VariO:9991', 'zorbled variant', 'a zorbled one', 1)")
    DBI::dbExecute(con, "INSERT INTO disease_ontology_set
      (disease_ontology_id_version, disease_ontology_id, disease_ontology_name, is_active)
      VALUES ('MONDO:99901', 'MONDO:99901', 'Zorbling syndrome', 1)")

    found <- mcp_repo_search(
      "zorbl", types = c("gene", "entity", "disease", "phenotype", "variant"), limit = 10L
    )
    expect_setequal(found$id, c("MONDO:99901", "HP:9990001", "VariO:9991"))
    # A synonym match is weaker than a term match and stronger than a word overlap.
    synonyms <- mcp_repo_search("quuxing", types = "phenotype", limit = 5L)
    expect_equal(synonyms$id, c("HP:9990002", "HP:9990001"))
  })
})

test_that("an approved entity stays visible when its disease entry becomes inactive", {
  with_mcp_test_reader(function(con) {
    seed_mcp_gene(con, "HGNC:99901", "GARY", "test receptor")
    insert <- function(table, values) {
      DBI::dbExecute(con, sprintf(
        "INSERT INTO %s (%s) VALUES (%s)", table, toString(names(values)), toString(rep("?", length(values)))
      ), params = unname(values))
    }
    insert("disease_ontology_set", list(
      disease_ontology_id_version = "OMIM:999001", disease_ontology_id = "OMIM:999001",
      disease_ontology_name = "Zorbling syndrome", is_active = 0L
    ))
    # A fresh database has no inheritance terms.
    DBI::dbExecute(con, "INSERT IGNORE INTO mode_of_inheritance_list
      (hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name, is_active)
      VALUES ('HP:0000006', 'Autosomal dominant inheritance', 1), ('HP:0000007', 'Autosomal recessive inheritance', 1)")
    # Entity 2 has no approved status, so it must stay hidden.
    for (i in 1:2) {
      insert("ndd_entity", list(
        entity_id = 990000L + i, hgnc_id = "HGNC:99901", disease_ontology_id_version = "OMIM:999001",
        hpo_mode_of_inheritance_term = c("HP:0000006", "HP:0000007")[[i]], ndd_phenotype = 1L,
        entry_user_id = 1L, is_active = 1L
      ))
      insert("ndd_entity_status", list(
        entity_id = 990000L + i, category_id = 1L, status_user_id = 1L, is_active = 2L - i, status_approved = 2L - i
      ))
      insert("ndd_entity_review", list(
        entity_id = 990000L + i, synopsis = "Text.", review_user_id = 1L, is_primary = 1L, review_approved = 1L
      ))
    }
    website <- DBI::dbGetQuery(con, "SELECT entity_id FROM ndd_entity_view WHERE hgnc_id = 'HGNC:99901'")
    expect_equal(as.integer(website$entity_id), 990001L)

    expect_equal(as.integer(mcp_repo_get_gene_entities("HGNC:99901")$entity_id), 990001L)
    expect_equal(as.integer(mcp_repo_find_entities_by_disease("Zorbling")$entity_id), 990001L)
    expect_equal(nrow(mcp_repo_get_entity_context(990001L)), 1L)
    comparison <- mcp_repo_get_gene_comparisons("HGNC:99901")
    expect_equal(comparison$list, "SysNDD")
    # The disease search lists the current vocabulary only.
    expect_equal(nrow(mcp_repo_search("Zorbling", types = "disease", limit = 5L)), 0L)
  })
})

test_that("phenotype correlations fill the limit with real pairs", {
  with_mcp_test_reader(function(con) {
    snapshot_id <- seed_mcp_snapshot(con, "phenotype_correlations")
    keys <- sprintf("Test term %02d", 1:40)
    seed_mcp_correlations(con, snapshot_id, keys, function(i, j) round(0.9 - (i + j) / 200, 5), "phenotype")
    DBI::dbExecute(
      con, "INSERT INTO phenotype_list (phenotype_id, HPO_term) VALUES ('HP:9990001', 'Test term 07')"
    )

    # 40 self-correlations of 1.0 sort before every real pair.
    rows <- mcp_analysis_repo_get_snapshot_phenotype_correlations(limit = 25L)
    expect_equal(nrow(rows), 25L)
    expect_false(any(rows$x == rows$y))

    triangle <- mcp_analysis_repo_get_snapshot_phenotype_correlations(limit = 50L, triangle_only = TRUE)
    expect_equal(nrow(triangle), 50L)
    pairs <- paste(pmin(triangle$x, triangle$y), pmax(triangle$x, triangle$y))
    expect_equal(anyDuplicated(pairs), 0L)

    by_id <- mcp_analysis_repo_get_snapshot_phenotype_correlations("hp:9990001", limit = 50L)
    expect_equal(nrow(by_id), 50L)
    expect_true(all(by_id$x == "Test term 07" | by_id$y == "Test term 07"))
    expect_equal(nrow(mcp_analysis_repo_get_snapshot_phenotype_correlations("HP:9999999")), 0L)

    by_name <- mcp_analysis_repo_get_snapshot_phenotype_correlations("term 07", limit = 50L)
    expect_equal(nrow(by_name), 50L)

    with_diagonal <- mcp_analysis_repo_get_snapshot_phenotype_correlations(drop_diagonal = FALSE, limit = 25L)
    expect_true(all(with_diagonal$x == with_diagonal$y))
  })
})

test_that("cluster correlations for a gene are not cut before the gene filter", {
  with_mcp_test_reader(function(con) {
    snapshot_id <- seed_mcp_snapshot(con, "phenotype_functional_correlations")
    keys <- c(sprintf("fc_%d", 1:20), sprintf("pc_%d", 1:5))
    # Cluster fc_20 has the weakest correlations of all.
    seed_mcp_correlations(
      con, snapshot_id, keys,
      function(i, j) if (20L %in% c(i, j)) 0.01 else 0.5, "phenotype_functional"
    )
    functional <- seed_mcp_snapshot(con, "functional_clusters", list(algorithm = "leiden"))
    DBI::dbExecute(con, "INSERT INTO analysis_snapshot_cluster (snapshot_id, cluster_kind, cluster_id)
      VALUES (?, 'functional', '20')", params = list(functional))
    DBI::dbExecute(con, "INSERT INTO analysis_snapshot_cluster_member
      (snapshot_id, cluster_kind, cluster_id, member_rank, hgnc_id, symbol)
      VALUES (?, 'functional', '20', 1, 'HGNC:99901', 'GARY')", params = list(functional))

    rows <- mcp_analysis_repo_get_snapshot_phenotype_functional_correlations(gene = "GARY", limit = 25L)
    expect_equal(nrow(rows), 25L)
    expect_true(all(rows$x == "fc_20" | rows$y == "fc_20"))
    expect_equal(
      nrow(mcp_analysis_repo_get_snapshot_phenotype_functional_correlations(gene = "NOSUCH")), 0L
    )
  })
})

test_that("the gene network returns the strongest edges and only their nodes", {
  with_mcp_test_reader(function(con) {
    snapshot_id <- seed_mcp_snapshot(
      con, "gene_network_edges", list(cluster_type = "clusters", min_confidence = 400L, max_edges = 10000L)
    )
    DBI::dbExecute(
      con,
      "INSERT INTO analysis_snapshot_network_node (snapshot_id, hgnc_id, symbol, cluster_id, display_order)
       WITH RECURSIVE n AS (SELECT 1 AS i UNION ALL SELECT i + 1 FROM n WHERE i < 900)
       SELECT ?, CONCAT('HGNC:', i), CONCAT('SYM', i), '1', i FROM n",
      params = list(snapshot_id)
    )
    # A chain. Rank is not confidence order: the builder sorts only when it cuts.
    DBI::dbExecute(
      con,
      "INSERT INTO analysis_snapshot_network_edge
         (snapshot_id, edge_rank, source_hgnc_id, target_hgnc_id, confidence)
       WITH RECURSIVE n AS (SELECT 1 AS i UNION ALL SELECT i + 1 FROM n WHERE i < 899)
       SELECT ?, i, CONCAT('HGNC:', i), CONCAT('HGNC:', i + 1), 0.4 + i / 2000 FROM n",
      params = list(snapshot_id)
    )

    network <- mcp_analysis_repo_get_snapshot_network(max_edges = 10L)
    expect_equal(nrow(network$edges), 10L)
    expect_equal(network$edges$source[[1]], "HGNC:899")
    expect_setequal(network$nodes$hgnc_id, unique(c(network$edges$source, network$edges$target)))
    expect_equal(network$metadata$matching_edge_count, 899L)
    expect_false(network$metadata$gene_filtered)

    for (gene in c("sym500", "HGNC:500", "500")) {
      one <- mcp_analysis_repo_get_snapshot_network(gene = gene)
      expect_setequal(one$nodes$hgnc_id, c("HGNC:499", "HGNC:500", "HGNC:501"))
      expect_equal(one$metadata$edge_count, 2L)
    }
    expect_equal(nrow(mcp_analysis_repo_get_snapshot_network(gene = "NOSUCH")$nodes), 0L)

    # The response budget drops nodes together with their edges.
    context <- mcp_get_gene_network_context(max_edges = 250L, max_response_chars = 5000L)
    edge_ids <- unlist(lapply(context$edges, function(edge) c(edge$source, edge$target)))
    node_ids <- vapply(context$nodes, function(node) node$hgnc_id, character(1))
    expect_setequal(node_ids, edge_ids)
    expect_lte(mcp_analysis_estimate_chars(context[c("nodes", "edges")]), 5000L)
    expect_equal(context$meta$edge_count, length(context$edges))
    expect_true(context$budget$truncated)
    expect_equal(context$budget$dropped_records, 250L - length(context$edges))
  })
})

test_that("mcp_public_entity merges into a single-entity lookup", {
  with_mcp_test_reader(function(con) {
    plan <- DBI::dbGetQuery(con, "EXPLAIN SELECT * FROM mcp_public_entity WHERE entity_id = 1")
    expect_false(any(plan$select_type %in% "DERIVED"))
  })
})

test_that("reader queries stay small enough for the optimizer", {
  with_mcp_test_reader(function(con) {
    # The public views are merged into the query that reads them. Each copy of
    # mcp_public_entity adds eight tables, and the time MySQL needs to choose a
    # join order grows with every table. Three copies took more than 30 seconds.
    DBI::dbExecute(con, "SET SESSION optimizer_search_depth = 1")
    withr::defer(DBI::dbExecute(con, "SET SESSION optimizer_search_depth = DEFAULT"))
    for (view in c("phenotype", "variation", "publication")) {
      plan <- DBI::dbGetQuery(con, paste0(
        "EXPLAIN SELECT rp.*, ev.symbol, ev.category, ev.last_update",
        " FROM mcp_public_review_", view, " rp",
        " JOIN mcp_public_entity ev ON ev.entity_id = rp.entity_id"
      ))
      expect_lte(nrow(plan), 20L)
    }
  })
})
