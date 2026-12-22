# Real-MySQL coverage for mcp_public_analysis_source_version (migration 060).
#
# The version decides whether every public analysis snapshot is still current, so
# it has to change when the SET of public rows changes, even if the number of
# rows and the newest date do not. Everything is written inside
# with_test_db_transaction() and rolled back.

library(testthat)
library(DBI)

skip_if_missing_source_version_schema <- function(conn) {
  if (!DBI::dbExistsTable(conn, "mcp_public_analysis_source_version")) {
    testthat::skip("mcp_public_analysis_source_version is not in the test database")
  }
}

.asv_version <- function(conn) {
  DBI::dbGetQuery(
    conn, "SELECT source_data_version FROM mcp_public_analysis_source_version"
  )$source_data_version[[1]]
}

# Two genes with one entity each. Entity A carries an approved status plus a
# newer-numbered pending one; both predate entity B's approved status, so neither
# the row count nor MAX(status_date) moves when A's pending status is approved.
.asv_seed <- function(conn) {
  exec <- function(sql) DBI::dbExecute(conn, sql)
  exec("SET FOREIGN_KEY_CHECKS = 0")
  exec("INSERT INTO non_alt_loci_set (hgnc_id, symbol)
        VALUES ('HGNC:99881', 'ASVA'), ('HGNC:99882', 'ASVB')")
  exec("INSERT INTO disease_ontology_set
          (disease_ontology_id_version, disease_ontology_id, disease_ontology_name)
        VALUES ('OMIM:990881', 'OMIM:990881', 'Source version fixture')")
  exec("INSERT INTO mode_of_inheritance_list
          (hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name, inheritance_filter)
        VALUES ('HP:9000881', 'Fixture inheritance', 'Other')")
  exec("INSERT INTO phenotype_list (phenotype_id, HPO_term)
        VALUES ('HP:9000882', 'Fixture term one'), ('HP:9000883', 'Fixture term two')")
  exec("INSERT INTO ndd_entity
          (entity_id, hgnc_id, hpo_mode_of_inheritance_term,
           disease_ontology_id_version, ndd_phenotype, entry_user_id, is_active)
        VALUES (990881, 'HGNC:99881', 'HP:9000881', 'OMIM:990881', 1, 1, 1),
               (990882, 'HGNC:99882', 'HP:9000881', 'OMIM:990881', 1, 1, 1)")
  exec("INSERT INTO ndd_entity_status
          (status_id, entity_id, category_id, is_active, status_date, status_user_id, status_approved)
        VALUES (990881, 990881, 1, 1, '2026-03-01 10:00:00', 1, 1),
               (990882, 990881, 2, 0, '2026-03-02 10:00:00', 1, 0),
               (990883, 990882, 1, 1, '2026-03-03 10:00:00', 1, 1)")
  exec("INSERT INTO ndd_entity_review
          (review_id, entity_id, is_primary, review_approved, review_date, review_user_id)
        VALUES (990881, 990881, 1, 1, '2026-03-01 10:00:00', 1),
               (990882, 990882, 1, 1, '2026-03-03 10:00:00', 1)")
  exec("INSERT INTO ndd_review_phenotype_connect
          (review_phenotype_id, review_id, phenotype_id, modifier_id, entity_id, phenotype_date, is_active)
        VALUES (990881, 990881, 'HP:9000882', 1, 990881, '2026-03-01 10:00:00', 1),
               (990882, 990882, 'HP:9000883', 1, 990882, '2026-03-03 10:00:00', 1)")
}

test_that("approving an older status changes the version", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_source_version_schema(conn)
    .asv_seed(conn)
    before <- .asv_version(conn)
    expect_match(before, "^[0-9a-f]{64}$")

    DBI::dbExecute(conn, "UPDATE ndd_entity_status SET is_active = 0 WHERE status_id = 990881")
    DBI::dbExecute(conn, "UPDATE ndd_entity_status
                             SET is_active = 1, status_approved = 1 WHERE status_id = 990882")
    category <- DBI::dbGetQuery(
      conn, "SELECT category_id FROM ndd_entity_view WHERE entity_id = 990881"
    )$category_id
    expect_equal(category, 2)
    expect_false(identical(.asv_version(conn), before))
  })
})

test_that("values swapped between two rows change the version", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_source_version_schema(conn)
    .asv_seed(conn)
    DBI::dbExecute(conn, "UPDATE ndd_entity_status SET category_id = 2 WHERE status_id = 990883")
    before_status <- .asv_version(conn)
    DBI::dbExecute(conn, "UPDATE ndd_entity_status
                             SET category_id = IF(status_id = 990881, 2, 1)
                           WHERE status_id IN (990881, 990883)")
    expect_false(identical(.asv_version(conn), before_status))

    before_phenotype <- .asv_version(conn)
    DBI::dbExecute(conn, "UPDATE ndd_review_phenotype_connect
                             SET phenotype_id = IF(review_phenotype_id = 990881, 'HP:9000883', 'HP:9000882')
                           WHERE review_phenotype_id IN (990881, 990882)")
    expect_false(identical(.asv_version(conn), before_phenotype))
  })
})

test_that("a modifier change on a public annotation changes the version", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_source_version_schema(conn)
    .asv_seed(conn)
    before <- .asv_version(conn)
    DBI::dbExecute(conn, "UPDATE ndd_review_phenotype_connect
                             SET modifier_id = 2 WHERE review_phenotype_id = 990881")
    expect_false(identical(.asv_version(conn), before))
  })
})

test_that("drafts and the session time zone leave the version alone", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_source_version_schema(conn)
    .asv_seed(conn)
    before <- .asv_version(conn)

    DBI::dbExecute(conn, "INSERT INTO ndd_entity_review
          (review_id, entity_id, is_primary, review_approved, review_date, review_user_id)
        VALUES (990883, 990881, 0, 0, '2026-04-01 10:00:00', 1)")
    DBI::dbExecute(conn, "UPDATE ndd_entity_status SET comment = 'draft note' WHERE status_id = 990882")
    expect_identical(.asv_version(conn), before)

    DBI::dbExecute(conn, "SET SESSION time_zone = '+05:30'")
    expect_identical(.asv_version(conn), before)
  })
})

test_that("the version is not limited by group_concat_max_len", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_source_version_schema(conn)
    .asv_seed(conn)
    default <- .asv_version(conn)
    DBI::dbExecute(conn, "SET SESSION group_concat_max_len = 4")
    expect_identical(.asv_version(conn), default)
  })
})

test_that("the deployed view matches the attested MCP hash", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_source_version_schema(conn)
    runtime <- DBI::dbGetQuery(conn, "SELECT VERSION() AS v, DATABASE() AS db")
    skip_if_not(grepl("^8[.]4[.]", runtime$v), "canonical view text is pinned for MySQL 8.4")
    contract <- new.env()
    source(file.path(get_api_dir(), "functions", "mcp-readonly-contract.R"), local = contract)
    stored <- DBI::dbGetQuery(
      conn,
      "SELECT VIEW_DEFINITION AS def FROM information_schema.VIEWS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'mcp_public_analysis_source_version'"
    )$def
    skip_if(!nzchar(stored), "the test account cannot read the view definition")
    expect_identical(
      as.character(contract$mcp_readonly_canonical_view_hash(stored, schema = runtime$db)),
      contract$mcp_readonly_canonical_view_hashes()[["mcp_public_analysis_source_version"]]
    )
  })
})
