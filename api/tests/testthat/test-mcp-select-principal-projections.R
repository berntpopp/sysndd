mcp_fixture_dir <- Sys.getenv("MCP_TEST_FIXTURE_DIR", "")
mcp_fixture_path <- if (nzchar(mcp_fixture_dir)) {
  file.path(mcp_fixture_dir, "helper-mcp-select-principal.R")
} else {
  testthat::test_path("helper-mcp-select-principal.R")
}
source(mcp_fixture_path, local = TRUE)

source(
  Sys.getenv(
    "MCP_MANIFEST_PATH",
    file.path(get_api_dir(), "functions", "migration-manifest.R")
  ),
  local = FALSE
)

migration_path <- Sys.getenv(
  "MCP_MIGRATION_PATH",
  file.path(get_api_dir(), "..", "db", "migrations", "044_mcp_public_read_projections.sql")
)
contract_path <- Sys.getenv(
  "MCP_CONTRACT_PATH",
  file.path(get_api_dir(), "functions", "mcp-readonly-contract.R")
)

test_that("migration 044 and contract freeze exactly 23 projections", {
  expect_true(file.exists(migration_path))
  expect_true(file.exists(contract_path))

  source(contract_path, local = FALSE)
  expected <- mcp_select_expected_columns()

  expect_identical(mcp_readonly_projection_names(), names(expected))
  expect_identical(mcp_readonly_projection_columns(), expected)
  expect_length(mcp_readonly_projection_names(), 23L)
})

test_that("all projections are explicit CURRENT_USER security-definer views", {
  sql <- paste(readLines(migration_path, warn = FALSE), collapse = "\n")
  executable_sql <- gsub("(?m)^\\s*--.*$", "", sql, perl = TRUE)
  expected <- mcp_select_expected_columns()

  expect_length(gregexpr("CREATE OR REPLACE", sql, fixed = TRUE)[[1]], 23L)
  expect_length(gregexpr("DEFINER = CURRENT_USER", sql, fixed = TRUE)[[1]], 23L)
  expect_length(gregexpr("SQL SECURITY DEFINER", sql, fixed = TRUE)[[1]], 23L)
  expect_false(grepl("SELECT\\s+\\*", executable_sql, perl = TRUE, ignore.case = TRUE))
  expect_false(grepl("CREATE\\s+(USER|ROLE)|GRANT\\s|REVOKE\\s|PASSWORD", executable_sql,
    perl = TRUE, ignore.case = TRUE
  ))

  for (view in names(expected)) {
    expect_match(sql, paste0("VIEW `", view, "`"), fixed = TRUE)
  }
})

test_that("projection contract freezes the bounded dependency DAG", {
  source(contract_path, local = FALSE)
  deps <- mcp_readonly_projection_dependencies()

  expect_identical(deps[names(mcp_select_expected_dependencies())], mcp_select_expected_dependencies())
  child_views <- grep("^mcp_public_analysis_(network|cluster|correlation)", names(deps), value = TRUE)
  expect_true(all(vapply(
    child_views,
    function(name) "mcp_public_analysis_manifest" %in% deps[[name]],
    logical(1)
  )))
})

test_that("contract derives normalized trusted definitions from migration 044", {
  source(contract_path, local = FALSE)
  definitions <- mcp_readonly_trusted_view_definitions(migration_path)

  expect_identical(names(definitions), mcp_readonly_projection_names())
  expect_true(all(nzchar(unname(definitions))))
  expect_true(all(!grepl("create or replace|definer|sql security", definitions)))
  expect_match(
    definitions[["mcp_public_analysis_manifest"]],
    "m.source_data_version=sv.source_data_version",
    fixed = TRUE
  )
})

test_that("trusted normalization matches MySQL canonical VIEW_DEFINITION", {
  source(contract_path, local = FALSE)
  source(file.path(get_api_dir(), "functions", "analysis-snapshot-presets.R"), local = FALSE)
  trusted <- mcp_readonly_trusted_view_definitions(
    mcp_readonly_projection_migration_paths(migration_path)
  )
  # The view cannot read the R constant, so both carry the version.
  stored <- paste0(
    "select `m`.`snapshot_id` AS `snapshot_id`,`m`.`analysis_type` AS `analysis_type`,",
    "`m`.`parameter_hash` AS `parameter_hash`,`m`.`schema_version` AS `schema_version`,",
    "`m`.`data_class` AS `data_class`,`m`.`generated_at` AS `generated_at`,",
    "`m`.`activated_at` AS `activated_at`,`m`.`stale_after` AS `stale_after`,",
    "`m`.`source_data_version` AS `source_data_version`,`m`.`parameters_json` AS `parameters_json`,",
    "`m`.`payload_hash` AS `payload_hash`,`m`.`algorithm_name` AS `algorithm_name`,",
    "`m`.`algorithm_version` AS `algorithm_version`,`m`.`row_counts_json` AS `row_counts_json` ",
    "from (`verify_a`.`analysis_snapshot_manifest` `m` join ",
    "`verify_a`.`mcp_public_analysis_source_version` `sv` on((`m`.`source_data_version` = ",
    "`verify_a`.`sv`.`source_data_version`))) where ((`m`.`public_ready` = 1) and ",
    "(`m`.`status` = 'public_ready') and (`m`.`stale_after` is not null) and ",
    "(`m`.`stale_after` > utc_timestamp()) and (`m`.`source_data_version` = ",
    "`verify_a`.`sv`.`source_data_version`) and (`m`.`schema_version` = '",
    ANALYSIS_SNAPSHOT_SCHEMA_VERSION, "'))"
  )

  expect_identical(
    mcp_readonly_normalize_view_sql(stored, schema = "verify_a"),
    trusted[["mcp_public_analysis_manifest"]]
  )
  expect_identical(
    as.character(unclass(mcp_readonly_canonical_view_hash(stored, schema = "verify_a"))),
    mcp_readonly_canonical_view_hashes()[["mcp_public_analysis_manifest"]]
  )

  malicious <- sub("'public_ready'", "'pending'", stored, fixed = TRUE)
  expect_false(identical(
    mcp_readonly_normalize_view_sql(malicious, schema = "verify_a"),
    trusted[["mcp_public_analysis_manifest"]]
  ))
})

test_that("canonical hashes preserve predicate grouping on MySQL 8.4", {
  source(contract_path, local = FALSE)
  hashes <- mcp_readonly_canonical_view_hashes()
  runtime <- mcp_readonly_canonical_hash_runtime()

  expect_identical(names(hashes), mcp_readonly_projection_names())
  expect_true(all(grepl("^[0-9a-f]{64}$", unname(hashes))))
  expect_identical(runtime, list(database_family = "MySQL", major_minor = "8.4"))

  trusted_grouping <- "select x from t where ((a=1) and ((b=1) or (c=1)))"
  hostile_grouping <- "select x from t where (((a=1) and (b=1)) or (c=1))"
  expect_false(identical(
    mcp_readonly_canonical_view_hash(trusted_grouping, schema = "verify_a"),
    mcp_readonly_canonical_view_hash(hostile_grouping, schema = "verify_a")
  ))
})

test_that("llm summary hash matches the MySQL 8.4 render of migration 054", {
  source(contract_path, local = FALSE)
  # VIEW_DEFINITION as MySQL 8.4.11 stores it after migration 054, captured from a
  # restored production dump. A hand-derived pin rejected it at provisioning time.
  stored <- paste0(
    "select `c`.`cache_id` AS `cache_id`,`sysndd_db`.`a`.`snapshot_id` AS ",
    "`snapshot_id`,`c`.`cluster_type` AS `cluster_type`,`c`.`cluster_number` AS ",
    "`cluster_number`,`c`.`cluster_hash` AS `cluster_hash`,`c`.`model_name` AS ",
    "`model_name`,`c`.`prompt_version` AS `prompt_version`,json_object('summary',",
    "json_extract(`c`.`summary_json`,'$.summary'),'key_themes',",
    "json_extract(`c`.`summary_json`,'$.key_themes'),'pathways',",
    "json_extract(`c`.`summary_json`,'$.pathways'),'tags',",
    "json_extract(`c`.`summary_json`,'$.tags'),'clinical_relevance',",
    "json_extract(`c`.`summary_json`,'$.clinical_relevance'),'confidence',",
    "json_extract(`c`.`summary_json`,'$.confidence'),'key_phenotype_themes',",
    "json_extract(`c`.`summary_json`,'$.key_phenotype_themes'),'notably_absent',",
    "json_extract(`c`.`summary_json`,'$.notably_absent'),'clinical_pattern',",
    "json_extract(`c`.`summary_json`,'$.clinical_pattern'),'syndrome_hints',",
    "json_extract(`c`.`summary_json`,'$.syndrome_hints'),'inheritance_patterns',",
    "json_extract(`c`.`summary_json`,'$.inheritance_patterns'),'data_quality_note',",
    "json_extract(`c`.`summary_json`,'$.data_quality_note')) AS `summary_json`,",
    "`c`.`tags` AS `tags`,`c`.`created_at` AS `created_at`,`c`.`validated_at` AS ",
    "`validated_at` from ((`sysndd_db`.`llm_cluster_summary_cache` `c` join ",
    "`sysndd_db`.`mcp_public_analysis_cluster` `a` ",
    "on(((`sysndd_db`.`a`.`cluster_kind` = `c`.`cluster_type`) and ",
    "(`sysndd_db`.`a`.`cluster_id` = (cast(`c`.`cluster_number` as char charset ",
    "utf8mb4) collate utf8mb4_unicode_ci)) and (`sysndd_db`.`a`.`cluster_hash` = ",
    "`c`.`cluster_hash`)))) join `sysndd_db`.`mcp_public_analysis_manifest` `m` ",
    "on(((`sysndd_db`.`m`.`snapshot_id` = `sysndd_db`.`a`.`snapshot_id`) and ",
    "(`sysndd_db`.`m`.`analysis_type` = (case `c`.`cluster_type` when 'functional' ",
    "then 'functional_clusters' when 'phenotype' then 'phenotype_clusters' end))))) ",
    "where ((`c`.`validation_status` = 'validated') and (`c`.`is_current` = 1) and ",
    "(`c`.`prompt_version` = '1.0'))"
  )
  keys <- regmatches(stored, gregexpr("json_object\\('([a-z_]+)'|,'([a-z_]+)',json_extract", stored))
  keys <- gsub("^json_object\\(|^,|,json_extract$|'", "", keys[[1L]])
  expect_identical(keys, mcp_readonly_llm_summary_json_keys())
  # Tie the captured render to the migration that owns the view, so editing 054
  # without re-capturing the render and re-pinning the hash fails here.
  m054 <- paste(readLines(file.path(
    get_api_dir(), "..", "db", "migrations", "054_mcp_llm_summary_drop_syndromicity.sql"
  ), warn = FALSE), collapse = "\n")
  m054 <- sub("(?s).*VIEW `mcp_public_llm_cluster_summary` AS\\s+(.*?);.*", "\\1", m054, perl = TRUE)
  expect_identical(
    mcp_readonly_normalize_view_sql(stored, schema = "sysndd_db"),
    mcp_readonly_normalize_view_sql(m054)
  )
  expect_identical(
    as.character(unclass(mcp_readonly_canonical_view_hash(stored, schema = "sysndd_db"))),
    mcp_readonly_canonical_view_hashes()[["mcp_public_llm_cluster_summary"]]
  )
})

test_that("entity view hash matches the MySQL 8.4 render of migration 063", {
  source(contract_path, local = FALSE)
  # VIEW_DEFINITION as MySQL 8.4.8 stores it after migration 063.
  stored <- paste0(
    "select `e`.`entity_id` AS `entity_id`,`e`.`hgnc_id` AS `hgnc_id`,`nal`.`symbol` AS ",
    "`symbol`,`e`.`disease_ontology_id_version` AS ",
    "`disease_ontology_id_version`,`d`.`disease_ontology_name` AS ",
    "`disease_ontology_name`,`e`.`hpo_mode_of_inheritance_term` AS ",
    "`hpo_mode_of_inheritance_term`,`moi`.`hpo_mode_of_inheritance_term_name` AS ",
    "`hpo_mode_of_inheritance_term_name`,`moi`.`inheritance_filter` AS ",
    "`inheritance_filter`,`e`.`ndd_phenotype` AS `ndd_phenotype`,`b`.`word_english` AS ",
    "`ndd_phenotype_word`,`e`.`entry_date` AS ",
    "`entry_date`,greatest(`e`.`entry_date`,`s`.`status_date`,coalesce(`r`.`review_date`,",
    "`e`.`entry_date`)) AS `last_update`,`sc`.`category` AS ",
    "`category`,`sc`.`category_id` AS `category_id` from (((((((`sysndd_db`.`ndd_entity` ",
    "`e` join `sysndd_db`.`non_alt_loci_set` `nal` on((`nal`.`hgnc_id` = ",
    "`e`.`hgnc_id`))) join `sysndd_db`.`disease_ontology_set` `d` ",
    "on((`d`.`disease_ontology_id_version` = `e`.`disease_ontology_id_version`))) join ",
    "`sysndd_db`.`mode_of_inheritance_list` `moi` ",
    "on((`moi`.`hpo_mode_of_inheritance_term` = `e`.`hpo_mode_of_inheritance_term`))) ",
    "join `sysndd_db`.`ndd_entity_status` `s` on(((`s`.`entity_id` = `e`.`entity_id`) ",
    "and (`s`.`is_active` = 1) and (`s`.`status_approved` = 1)))) join ",
    "`sysndd_db`.`ndd_entity_status_categories_list` `sc` on((`sc`.`category_id` = ",
    "`s`.`category_id`))) join `sysndd_db`.`boolean_list` `b` on((`b`.`logical` = ",
    "`e`.`ndd_phenotype`))) left join `sysndd_db`.`ndd_entity_review` `r` ",
    "on(((`r`.`entity_id` = `e`.`entity_id`) and (`r`.`is_primary` = 1) and ",
    "(`r`.`review_approved` = 1)))) where ((`e`.`is_active` = 1) and (`nal`.`status` = ",
    "'Approved') and (`d`.`is_active` = 1) and (`moi`.`is_active` = 1) and ",
    "(`sc`.`is_active` = 1))"
  )
  migration <- file.path(
    get_api_dir(), "..", "db", "migrations", "063_mcp_public_entity_direct_review_join.sql"
  )
  # Tie the captured render to the migration that owns the view.
  m063 <- paste(readLines(migration, warn = FALSE), collapse = "\n")
  m063 <- sub("(?s).*VIEW `mcp_public_entity` AS\\s+(.*?);.*", "\\1", m063, perl = TRUE)
  expect_identical(
    mcp_readonly_normalize_view_sql(stored, schema = "sysndd_db"),
    mcp_readonly_normalize_view_sql(m063)
  )
  expect_identical(
    as.character(unclass(mcp_readonly_canonical_view_hash(stored, schema = "sysndd_db"))),
    mcp_readonly_canonical_view_hashes()[["mcp_public_entity"]]
  )
})

test_that("the last projection migration that names a view defines it", {
  source(contract_path, local = FALSE)
  paths <- mcp_readonly_projection_migration_paths(migration_path)
  expect_true(all(file.exists(paths)))

  # A migration that touches a projection must be on the list. Otherwise the
  # provisioner and the live verifier work with an outdated definition.
  all_migrations <- list.files(dirname(migration_path), pattern = "[.]sql$", full.names = TRUE)
  defines_projection <- vapply(all_migrations, function(path) {
    any(grepl("VIEW `mcp_public_", readLines(path, warn = FALSE), fixed = TRUE))
  }, logical(1))
  expect_identical(basename(all_migrations[defines_projection]), basename(paths))

  current <- mcp_readonly_trusted_view_definitions(paths)
  expect_setequal(names(current), mcp_readonly_projection_names())
  expect_false(grepl("groupby", current[["mcp_public_entity"]], fixed = TRUE))
  original <- mcp_readonly_trusted_view_definitions(migration_path)
  expect_true(grepl("groupby", original[["mcp_public_entity"]], fixed = TRUE))
  expect_identical(current[["mcp_public_review"]], original[["mcp_public_review"]])
})

test_that("migration enforces public lifecycle and confidentiality gates", {
  sql <- paste(readLines(migration_path, warn = FALSE), collapse = "\n")

  required <- c(
    "nal.`status` = 'Approved'", "e.`is_active` = 1",
    "r.`is_primary` = 1", "r.`review_approved` = 1",
    "c.`is_active` = 1", "rpj.`is_reviewed` = 1",
    "m.`public_ready` = 1", "m.`status` = 'public_ready'",
    "m.`stale_after` IS NOT NULL", "m.`stale_after` > UTC_TIMESTAMP()",
    "m.`source_data_version` = sv.`source_data_version`",
    "m.`schema_version` = '1.2'", "r.`import_status` = 'active'",
    "r.`is_active` = 1", "c.`validation_status` = 'validated'",
    "c.`is_current` = 1", "c.`prompt_version` = '1.0'"
  )
  for (predicate in required) expect_match(sql, predicate, fixed = TRUE)

  forbidden <- c(
    "review_user_id", "approving_user_id", "comment", "last_error_message",
    "generated_by_job_id", "warnings_json", "package_versions_json",
    "source_archive_name", "source_archive_checksum", "source_archive_bytes"
  )
  for (column in forbidden) {
    expect_false(any(vapply(mcp_select_expected_columns(), function(cols) column %in% cols, logical(1))))
  }
})

test_that("source version formula and derived-content allowlists are frozen", {
  sql <- paste(readLines(migration_path, warn = FALSE), collapse = "\n")
  source(file.path(get_api_dir(), "functions", "llm-summary-config.R"), local = FALSE)

  # Migration 060 owns the source-version view; 044 created the first form of it.
  m060 <- paste(readLines(file.path(
    get_api_dir(), "..", "db", "migrations", "060_analysis_source_version_row_identity.sql"
  ), warn = FALSE), collapse = "\n")
  m060 <- gsub("(?m)^\\s*--.*$", "", m060, perl = TRUE)
  source_formula <- c(
    "FROM `ndd_entity_view` e",
    "r.`is_primary` = 1 AND r.`review_approved` = 1",
    "rpc.`is_active` = 1",
    "s.`is_active` = 1 AND s.`status_approved` = 1"
  )
  for (fragment in source_formula) expect_match(m060, fragment, fixed = TRUE)
  # One order-independent digest per source; GROUP_CONCAT would be cut silently.
  expect_length(gregexpr("BIT_XOR(UNHEX(SHA2(", m060, fixed = TRUE)[[1]], 4L)
  expect_false(grepl("GROUP_CONCAT", m060, ignore.case = TRUE))
  expect_match(sql, paste0("c.`prompt_version` = '", LLM_SUMMARY_PROMPT_VERSION, "'"), fixed = TRUE)

  allowed_json_keys <- c(
    "summary", "key_themes", "pathways", "tags", "clinical_relevance", "confidence",
    "key_phenotype_themes", "notably_absent", "clinical_pattern", "syndrome_hints",
    "inheritance_patterns", "data_quality_note"
  )
  expect_identical(mcp_readonly_llm_summary_json_keys(), allowed_json_keys)
  expect_false(grepl("judge|reasoning|validation_status", paste(allowed_json_keys, collapse = "|")))
})

test_that("manifest advances contiguously to the latest migration", {
  expect_identical(EXPECTED_LATEST_MIGRATION, "066_mcp_public_analysis_manifest_schema_1_3.sql")
  expect_identical(EXPECTED_MIGRATION_COUNT, 63L)
})
