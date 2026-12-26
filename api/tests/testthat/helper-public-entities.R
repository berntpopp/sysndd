# tests/testthat/helper-public-entities.R
#
# A small set of approved entities for tests that run read paths against the
# real schema. Call inside with_test_db_transaction(), with its connection as
# the `pool`, so that everything is rolled back.

PUBLIC_ENTITY_FIXTURE_TABLES <- c(
  "ndd_entity_view", "ndd_entity_review", "ndd_entity_status", "ndd_review_phenotype_connect",
  "ndd_review_variation_ontology_connect", "ndd_review_publication_join", "boolean_list", "modifier_list"
)

#' Insert five approved entities on three genes
#'
#' Identifiers start at 990001 to stay clear of residue from other tests.
#' Phenotypes of the entities are given by `phenotypes`, a tibble of entity
#' (1-5), phenotype_id and modifier_id; `variants` likewise with vario_id.
#' Entity 5 has no review.
insert_public_entities <- function(con, phenotypes = NULL, variants = NULL, publications = NULL) {
  missing <- setdiff(PUBLIC_ENTITY_FIXTURE_TABLES, DBI::dbListTables(con))
  if (length(missing) > 0) {
    testthat::skip(paste("schema is not loaded:", paste(missing, collapse = ", ")))
  }
  run <- function(sql, ...) DBI::dbExecute(con, sql, params = if (...length() > 0) list(...))

  run("INSERT INTO `user` (user_id, user_name) VALUES (990001, ?)", "public-entities-fixture")
  genes <- list(c("HGNC:99001", "FXA1"), c("HGNC:99002", "FXB2"), c("HGNC:99003", "FXC3"))
  for (gene in genes) {
    run("INSERT INTO non_alt_loci_set (hgnc_id, symbol, name) VALUES (?, ?, ?)", gene[1], gene[2], paste("fixture gene", gene[2]))
  }
  diseases <- c("Fixture syndrome (early onset), type 1", "Fixture syndrome 2", "B\u00f6rjeson fixture disease")
  for (i in 1:3) {
    run(
      "INSERT INTO disease_ontology_set (disease_ontology_id_version, disease_ontology_id, disease_ontology_name, is_active)
       VALUES (?, ?, ?, 1)",
      sprintf("OMIM:99900%d_1", i), sprintf("OMIM:99900%d", i), diseases[i]
    )
  }
  run(
    "INSERT IGNORE INTO mode_of_inheritance_list
       (hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name, inheritance_filter, is_active, sort)
     VALUES ('HP:9990006', 'Fixture dominant inheritance', 'Autosomal dominant', 1, 1),
            ('HP:9990007', 'Fixture recessive inheritance', 'Autosomal recessive', 1, 2)"
  )

  entities <- tibble::tribble(
    ~entity_id, ~hgnc_id,     ~disease,        ~moi,         ~ndd, ~category_id, ~entry_date,
    990001L,    "HGNC:99001", "OMIM:999001_1", "HP:9990006", 1L,   1L,           "2020-01-10",
    990002L,    "HGNC:99001", "OMIM:999002_1", "HP:9990006", 1L,   1L,           "2020-02-10",
    990003L,    "HGNC:99001", "OMIM:999003_1", "HP:9990007", 1L,   3L,           "2021-03-10",
    990004L,    "HGNC:99002", "OMIM:999001_1", "HP:9990006", 1L,   1L,           "2021-04-10",
    990005L,    "HGNC:99003", "OMIM:999001_1", "HP:9990007", 0L,   2L,           "2022-05-10"
  )
  for (i in seq_len(nrow(entities))) {
    e <- entities[i, ]
    run(
      "INSERT INTO ndd_entity (entity_id, hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version,
         ndd_phenotype, entry_date, entry_user_id, is_active) VALUES (?, ?, ?, ?, ?, ?, 990001, 1)",
      e$entity_id, e$hgnc_id, e$moi, e$disease, e$ndd, e$entry_date
    )
    run(
      "INSERT INTO ndd_entity_status (status_id, entity_id, category_id, is_active, status_date, status_user_id, status_approved)
       VALUES (?, ?, ?, 1, ?, 990001, 1)",
      e$entity_id, e$entity_id, e$category_id, e$entry_date
    )
    if (i < 5) {
      run(
        "INSERT INTO ndd_entity_review (review_id, entity_id, synopsis, is_primary, review_date, review_user_id, review_approved)
         VALUES (?, ?, ?, 1, ?, 990001, 1)",
        e$entity_id, e$entity_id, paste("synopsis", i), e$entry_date
      )
    }
  }

  for (i in seq_len(NROW(phenotypes))) {
    p <- phenotypes[i, ]
    run("INSERT IGNORE INTO phenotype_list (phenotype_id, HPO_term) VALUES (?, ?)", p$phenotype_id, paste("term", p$phenotype_id))
    run(
      "INSERT INTO ndd_review_phenotype_connect (review_id, phenotype_id, modifier_id, entity_id, is_active) VALUES (?, ?, ?, ?, 1)",
      990000L + p$entity, p$phenotype_id, p$modifier_id, 990000L + p$entity
    )
  }
  for (i in seq_len(NROW(variants))) {
    v <- variants[i, ]
    run("INSERT IGNORE INTO variation_ontology_list (vario_id, vario_name, is_active) VALUES (?, ?, 1)", v$vario_id, paste("term", v$vario_id))
    run(
      "INSERT INTO ndd_review_variation_ontology_connect (review_id, vario_id, modifier_id, entity_id, is_active) VALUES (?, ?, ?, ?, 1)",
      990000L + v$entity, v$vario_id, v$modifier_id, 990000L + v$entity
    )
  }
  for (i in seq_len(NROW(publications))) {
    p <- publications[i, ]
    run("INSERT IGNORE INTO publication (publication_id, Title) VALUES (?, 'fixture paper')", p$publication_id)
    run(
      "INSERT INTO ndd_review_publication_join (review_id, entity_id, publication_id, publication_type, is_reviewed)
       VALUES (?, ?, ?, 'additional_references', 1)",
      990000L + p$entity, 990000L + p$entity, p$publication_id
    )
  }
  invisible(entities)
}
