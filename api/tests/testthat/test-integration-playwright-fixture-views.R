# The Playwright fixture replaces production read views after the migrations have
# run. A replaced view that lacks a column of the migrated view breaks every
# endpoint that reads the column, but only on the E2E and screenshot stack, which
# CI does not start. These tests run the fixture's SELECTs next to the migrated
# views on real MySQL. They create no views, because MySQL would commit the DDL.

library(testthat)
library(DBI)

fixture_view_repo_file <- function(...) file.path(get_api_dir(), "..", ...)

# Named character vector: view name -> SELECT body.
fixture_view_definitions <- function(path) {
  sql <- readLines(path, warn = FALSE)
  sql <- paste(sql[!grepl("^\\s*--", sql)], collapse = "\n")
  matches <- regmatches(sql, gregexpr(
    "(?is)CREATE\\s+(OR\\s+REPLACE\\s+)?[^;]*?\\bVIEW\\s+[^;]+;", sql,
    perl = TRUE
  ))[[1]]
  pattern <- "(?is)^.*?\\bVIEW\\s+`?(\\w+)`?\\s+AS\\s+(.+);$"
  setNames(
    sub(pattern, "\\2", matches, perl = TRUE),
    sub(pattern, "\\1", matches, perl = TRUE)
  )
}

fixture_view_baseline <- function() {
  path <- fixture_view_repo_file("db", "fixtures", "playwright_e2e_baseline.sql")
  skip_if_not(file.exists(path), "db/fixtures is not mounted")
  views <- fixture_view_definitions(path)
  stopifnot("ndd_entity_view" %in% names(views))
  views
}

skip_if_missing_fixture_view_schema <- function(conn) {
  if (!DBI::dbExistsTable(conn, "ndd_entity_view")) {
    testthat::skip("the core read views are not in the test database")
  }
}

# Entity 990891 is public. 990892 has a primary review that nobody approved yet,
# 990893 is inactive, and 990894 has only a pending status.
seed_fixture_view_rows <- function(conn) {
  exec <- function(sql) DBI::dbExecute(conn, sql)
  exec("SET FOREIGN_KEY_CHECKS = 0")
  exec("INSERT INTO non_alt_loci_set (hgnc_id, symbol)
        VALUES ('HGNC:99891', 'PWVA'), ('HGNC:99892', 'PWVB'),
               ('HGNC:99893', 'PWVC'), ('HGNC:99894', 'PWVD')")
  exec("INSERT INTO disease_ontology_set
          (disease_ontology_id_version, disease_ontology_id, disease_ontology_name)
        VALUES ('OMIM:990891', 'OMIM:990891', 'Fixture view disease')")
  exec("INSERT INTO mode_of_inheritance_list
          (hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name, inheritance_filter)
        VALUES ('HP:9000891', 'Fixture inheritance', 'Other')")
  exec("INSERT INTO phenotype_list (phenotype_id, HPO_term) VALUES ('HP:9000892', 'Fixture term')")
  exec("INSERT INTO variation_ontology_list (vario_id, vario_name, definition)
        VALUES ('VariO:9891', 'Fixture variation', 'Fixture definition')")
  exec("INSERT INTO ndd_entity
          (entity_id, hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version,
           ndd_phenotype, entry_user_id, entry_date, is_active)
        VALUES (990891, 'HGNC:99891', 'HP:9000891', 'OMIM:990891', 1, 1, '2026-01-01', 1),
               (990892, 'HGNC:99892', 'HP:9000891', 'OMIM:990891', 1, 1, '2026-01-01', 1),
               (990893, 'HGNC:99893', 'HP:9000891', 'OMIM:990891', 1, 1, '2026-01-01', 0),
               (990894, 'HGNC:99894', 'HP:9000891', 'OMIM:990891', 1, 1, '2026-01-01', 1)")
  exec("INSERT INTO ndd_entity_status
          (status_id, entity_id, category_id, is_active, status_date, status_user_id, status_approved)
        VALUES (990891, 990891, 1, 1, '2026-02-01', 1, 1),
               (990892, 990892, 1, 1, '2026-02-02', 1, 1),
               (990893, 990893, 1, 1, '2026-02-03', 1, 1),
               (990894, 990894, 1, 0, '2026-02-04', 1, 0)")
  exec("INSERT INTO ndd_entity_review
          (review_id, entity_id, is_primary, review_approved, review_date, review_user_id)
        VALUES (990891, 990891, 1, 1, '2026-03-01', 1),
               (990892, 990892, 1, 0, '2026-03-02', 1)")
  exec("INSERT INTO ndd_review_phenotype_connect
          (review_phenotype_id, review_id, phenotype_id, modifier_id, entity_id, is_active)
        VALUES (990891, 990891, 'HP:9000892', 1, 990891, 1),
               (990892, 990892, 'HP:9000892', 1, 990892, 1)")
  exec("INSERT INTO ndd_review_variation_ontology_connect
          (review_vario_id, review_id, vario_id, modifier_id, entity_id, is_active)
        VALUES (990891, 990891, 'VariO:9891', 1, 990891, 1),
               (990892, 990892, 'VariO:9891', 1, 990892, 1)")
}

test_that("every view of the E2E fixture has exactly the columns of the migrated view", {
  views <- fixture_view_baseline()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_fixture_view_schema(conn)
    for (name in names(views)) {
      migrated <- names(DBI::dbGetQuery(conn, sprintf("SELECT * FROM `%s` LIMIT 0", name)))
      fixture <- names(DBI::dbGetQuery(conn, sprintf("SELECT * FROM (%s) f LIMIT 0", views[[name]])))
      expect_identical(fixture, migrated, info = name)
    }
  })
})

test_that("every view of the E2E fixture returns the rows of the migrated view", {
  views <- fixture_view_baseline()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    skip_if_missing_fixture_view_schema(conn)
    seed_fixture_view_rows(conn)
    read_sorted <- function(from) {
      rows <- DBI::dbGetQuery(conn, sprintf("SELECT * FROM %s", from))
      rows <- rows[do.call(order, unname(lapply(rows, as.character))), , drop = FALSE]
      rownames(rows) <- NULL
      rows
    }
    for (name in names(views)) {
      migrated <- read_sorted(sprintf("`%s`", name))
      expect_gt(nrow(migrated), 0L)
      expect_equal(read_sorted(sprintf("(%s) f", views[[name]])), migrated, info = name)
    }
    entity <- DBI::dbGetQuery(
      conn,
      sprintf(
        "SELECT entity_id, DATE_FORMAT(last_update, '%%Y-%%m-%%d') AS last_update
           FROM (%s) f WHERE entity_id > 990890 ORDER BY entity_id",
        views[["ndd_entity_view"]]
      )
    )
    expect_equal(entity$last_update, c("2026-03-01", "2026-02-02"))
  })
})

test_that("no other fixture replaces a view without this comparison", {
  files <- c(
    list.files(fixture_view_repo_file("db", "fixtures"), "[.]sql$", full.names = TRUE),
    list.files(fixture_view_repo_file("app", "tests"), "[.]sql$",
      full.names = TRUE, recursive = TRUE
    )
  )
  skip_if(length(files) == 0L, "db/fixtures is not mounted")
  defines_view <- vapply(files, function(f) length(fixture_view_definitions(f)) > 0L, logical(1))
  expect_identical(basename(files[defines_view]), "playwright_e2e_baseline.sql")
})
