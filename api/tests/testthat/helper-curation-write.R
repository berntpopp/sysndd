# tests/testthat/helper-curation-write.R
#
# Fixtures for the curation write path (review/status save, approval, re-review)
# against the real schema. Everything is seeded on the caller's connection, so
# with_test_db_transaction() rolls it back.

#' Source the curation write path in production order
#'
#' @param envir Environment the test file runs in; stubs assigned there win.
source_curation_write_stack <- function(envir = parent.frame()) {
  files <- c(
    "core/errors.R",
    "functions/response-helpers.R",
    "functions/db-helpers.R",
    "functions/db-transaction-scope.R",
    "functions/re-review-sync.R",
    "functions/publication-write-preparation.R",
    "functions/publication-repository.R",
    "functions/phenotype-repository.R",
    "functions/ontology-repository.R",
    "functions/curation-approval.R",
    "functions/curation-write-target.R",
    "functions/re-review-batch-repository.R",
    "functions/review-repository.R",
    "functions/review-write-payload.R",
    "functions/status-repository.R",
    "functions/variation-provenance-evidence.R",
    "functions/variation-provenance-repository.R",
    "functions/variation-provenance-reconcile.R",
    "functions/variation-provenance-approval.R",
    "services/review-write-service.R",
    "services/status-write-service.R",
    "services/approval-service.R",
    "services/re-review-selection-service.R",
    "services/re-review-service.R",
    "services/re-review-refusal-service.R",
    "services/re-review-workflow-endpoint-service.R"
  )
  for (file in files) source_api_file(file, local = FALSE, envir = envir)
  # Helper files live in an outer environment and cannot see the services, so
  # give the test file its own copies of the helpers that call them.
  for (name in c("curation_save_review", "curation_save_status")) {
    helper <- base::get(name)
    environment(helper) <- envir
    assign(name, helper, envir = envir)
  }
  invisible(files)
}

skip_if_missing_curation_schema <- function() {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  on.exit(DBI::dbDisconnect(conn), add = TRUE)
  required <- c(
    "ndd_entity", "ndd_entity_review", "ndd_entity_status", "re_review_entity_connect",
    "re_review_assignment", "re_review_batch_info", "variation_ontology_assertion"
  )
  missing <- required[!vapply(required, DBI::dbExistsTable, logical(1), conn = conn)]
  if (length(missing) > 0L) {
    testthat::skip(paste("Schema not loaded; missing:", paste(missing, collapse = ", ")))
  }
}

curation_insert <- function(conn, table, ...) {
  values <- list(...)
  DBI::dbExecute(
    conn,
    sprintf(
      "INSERT INTO `%s` (%s) VALUES (%s)", table,
      paste(names(values), collapse = ", "), paste(rep("?", length(values)), collapse = ", ")
    ),
    params = unname(values)
  )
  as.integer(DBI::dbGetQuery(conn, "SELECT LAST_INSERT_ID() AS id")$id[[1L]])
}

#' One published entity: a live review with one publication, phenotype and
#' variation term, a live status, and an open re-review assigned to `reviewer`
#'
#' @param conn DBI connection.
#' @param entity_id Integer; also used as the batch number.
#' @return Named list of ids.
curation_seed <- function(conn, entity_id = 880100L) {
  f <- list(
    curator = 880001L, reviewer = 880002L, other_reviewer = 880003L,
    entity_id = entity_id, batch = entity_id,
    publication_id = "PMID:880001", publication_2 = "PMID:880002",
    phenotype_id = "HP:8800001", phenotype_2 = "HP:8800002",
    vario_id = "VariO:8801", vario_2 = "VariO:8802"
  )
  for (user in c("curator", "reviewer", "other_reviewer")) {
    DBI::dbExecute(
      conn, "INSERT IGNORE INTO `user` (user_id, user_name) VALUES (?, ?)",
      params = list(f[[user]], paste0("curation-test-", user))
    )
  }
  seed_lookup <- function(table, column, values) {
    for (value in values) {
      DBI::dbExecute(
        conn, sprintf("INSERT IGNORE INTO %s (%s) VALUES (?)", table, column), params = list(value)
      )
    }
  }
  seed_lookup("publication", "publication_id", c(f$publication_id, f$publication_2))
  seed_lookup("phenotype_list", "phenotype_id", c(f$phenotype_id, f$phenotype_2))
  seed_lookup("variation_ontology_list", "vario_id", c(f$vario_id, f$vario_2))
  seed_lookup("modifier_list", "modifier_id", c(1L, 5L))
  seed_lookup("ndd_entity_status_categories_list", "category_id", 1:4)

  curation_insert(conn, "ndd_entity", entity_id = entity_id, entry_user_id = f$curator)
  f$live_review <- curation_insert(
    conn, "ndd_entity_review",
    entity_id = entity_id, synopsis = "Approved text.", comment = "approved comment",
    review_user_id = f$curator, is_primary = 1L, review_approved = 1L,
    approving_user_id = f$curator
  )
  curation_insert(
    conn, "ndd_review_publication_join",
    review_id = f$live_review, entity_id = entity_id, publication_id = f$publication_id,
    publication_type = "additional_references"
  )
  curation_insert(
    conn, "ndd_review_phenotype_connect",
    review_id = f$live_review, entity_id = entity_id, phenotype_id = f$phenotype_id, modifier_id = 1L
  )
  curation_insert(
    conn, "ndd_review_variation_ontology_connect",
    review_id = f$live_review, entity_id = entity_id, vario_id = f$vario_id, modifier_id = 1L
  )
  f$live_status <- curation_insert(
    conn, "ndd_entity_status",
    entity_id = entity_id, category_id = 1L, comment = "approved status comment", problematic = 0L,
    status_user_id = f$curator, is_active = 1L, status_approved = 1L, approving_user_id = f$curator
  )
  f$re_review <- curation_seed_re_review(conn, f, f$batch, user_id = f$reviewer)
  f
}

#' Link the fixture's live rows into a re-review batch
curation_seed_re_review <- function(conn, f, batch, user_id = NULL, approved = 0L) {
  id <- curation_insert(
    conn, "re_review_entity_connect",
    entity_id = f$entity_id, re_review_batch = batch, review_id = f$live_review,
    status_id = f$live_status, re_review_review_saved = 0L, re_review_status_saved = 0L,
    re_review_submitted = 0L, re_review_approved = approved
  )
  if (!is.null(user_id)) {
    curation_insert(conn, "re_review_assignment", user_id = user_id, re_review_batch = batch)
  }
  id
}

curation_row <- function(conn, table, id_column, id) {
  as.list(DBI::dbGetQuery(
    conn, sprintf("SELECT * FROM %s WHERE %s = ?", table, id_column), params = list(id)
  ))
}
curation_review <- function(conn, id) curation_row(conn, "ndd_entity_review", "review_id", id)
curation_status <- function(conn, id) curation_row(conn, "ndd_entity_status", "status_id", id)
curation_link <- function(conn, id) {
  curation_row(conn, "re_review_entity_connect", "re_review_entity_id", id)
}

#' Everything a review serves, for comparing "before" with "after"
curation_review_content <- function(conn, review_id) {
  read <- function(sql) DBI::dbGetQuery(conn, sql, params = list(review_id))
  list(
    review = read("SELECT * FROM ndd_entity_review WHERE review_id = ?"),
    publications = read(
      "SELECT publication_id, publication_type FROM ndd_review_publication_join
       WHERE review_id = ? ORDER BY publication_id"
    ),
    phenotypes = read(
      "SELECT phenotype_id, modifier_id FROM ndd_review_phenotype_connect
       WHERE review_id = ? AND is_active = 1 ORDER BY phenotype_id"
    ),
    variation = read(
      "SELECT vario_id, modifier_id FROM ndd_review_variation_ontology_connect
       WHERE review_id = ? AND is_active = 1 ORDER BY vario_id"
    )
  )
}

#' Save a review the way the endpoint does, as `reviewer` in a re-review
curation_save_review <- function(conn, f, synopsis, review_id = f$live_review, method = "PUT",
                                 user_id = f$reviewer, user_role = "Reviewer", re_review = TRUE,
                                 publications = f$publication_2, phenotypes = f$phenotype_2,
                                 variation = f$vario_2, extra = list(), ...) {
  as_publications <- tibble::tibble(
    publication_id = as.character(publications),
    publication_type = rep("additional_references", length(publications))
  )
  as_terms <- function(ids, field) {
    out <- tibble::tibble(id = as.character(ids), modifier_id = rep(1L, length(ids)))
    names(out)[[1L]] <- field
    out
  }
  body <- c(list(entity_id = f$entity_id, synopsis = synopsis), extra)
  if (identical(method, "PUT")) body$review_id <- review_id
  svc_review_write(
    method = method, review_data = body, publications = as_publications,
    phenotypes = as_terms(phenotypes, "phenotype_id"),
    variation_ontology = as_terms(variation, "vario_id"),
    re_review = re_review, review_user_id = user_id, user_role = user_role, db = conn, ...
  )
}

curation_save_status <- function(conn, f, body, method = "PUT", user_id = f$reviewer,
                                 user_role = "Reviewer", re_review = TRUE, ...) {
  svc_status_write(
    method = method, status_data = body, user_id = user_id, user_role = user_role, db = conn,
    re_review = re_review, ...
  )
}

#' Make every write statement check that no entity has two live approved rows
#'
#' The database enforces this per statement, not per transaction, so an approval
#' must not pass through such a state. Assign the result over
#' `db_execute_statement` in the test's environment.
curation_checked_statement <- function(real_statement) {
  force(real_statement)
  function(sql, params = list(), conn = NULL) {
    conn <- conn %||% getOption(".test_db_con")
    result <- real_statement(sql, params, conn = conn)
    twice_live <- DBI::dbGetQuery(conn, "
      SELECT entity_id FROM ndd_entity_review WHERE is_primary = 1 AND review_approved = 1
        GROUP BY entity_id HAVING COUNT(*) > 1
      UNION ALL
      SELECT entity_id FROM ndd_entity_status WHERE is_active = 1 AND status_approved = 1
        GROUP BY entity_id HAVING COUNT(*) > 1")
    if (nrow(twice_live) > 0L) {
      stop("two live approved rows for one entity after: ", sql)
    }
    result
  }
}

#' Give a seeded entity the gene, disease and inheritance that make it public
#'
#' ndd_entity_view inner-joins all of them. One gene per entity, because batch
#' selection never splits a gene.
curation_publish_entity <- function(conn, entity_id) {
  hgnc_id <- paste0("HGNC:", entity_id %% 10000L)
  ontology <- paste0("OMIM:", entity_id)
  DBI::dbExecute(
    conn, "INSERT INTO non_alt_loci_set (hgnc_id, symbol) VALUES (?, ?)",
    params = list(hgnc_id, paste0("CWTEST", entity_id))
  )
  DBI::dbExecute(
    conn, "INSERT IGNORE INTO mode_of_inheritance_list
             (hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name) VALUES (?, ?)",
    params = list("HP:8800009", "test inheritance")
  )
  DBI::dbExecute(
    conn, "INSERT INTO disease_ontology_set
             (disease_ontology_id_version, disease_ontology_id, disease_ontology_name,
              disease_ontology_source, disease_ontology_is_specific, is_active)
           VALUES (?, ?, 'test disease', 'mim2gene', 1, 1)",
    params = list(ontology, ontology)
  )
  DBI::dbExecute(
    conn, "UPDATE ndd_entity SET hgnc_id = ?, disease_ontology_id_version = ?, ndd_phenotype = 1,
             hpo_mode_of_inheritance_term = 'HP:8800009' WHERE entity_id = ?",
    params = list(hgnc_id, ontology, entity_id)
  )
  list(hgnc_id = hgnc_id, ontology = ontology)
}

#' Seed committed entities for tests that need more than one connection
#'
#' Another connection cannot see the rows of an open test transaction, so these
#' are committed and deleted again when the calling test ends.
#'
#' @param entity_ids Integer vector, see curation_seed().
#' @param frame Environment whose exit triggers the cleanup.
#' @return list(conn, seeds) with one curation_seed() result per entity.
curation_seed_committed <- function(entity_ids, frame = parent.frame()) {
  setup <- get_test_db_connection()
  cleanup <- function() {
    for (entity_id in entity_ids) {
      for (table in c(
        "re_review_entity_connect", "ndd_review_publication_join", "ndd_review_phenotype_connect",
        "ndd_review_variation_ontology_connect", "ndd_entity_status", "ndd_entity_review",
        "ndd_entity"
      )) {
        DBI::dbExecute(
          setup, sprintf("DELETE FROM %s WHERE entity_id = ?", table), params = list(entity_id)
        )
      }
      DBI::dbExecute(
        setup, "DELETE FROM re_review_assignment WHERE re_review_batch = ?", params = list(entity_id)
      )
    }
    DBI::dbExecute(setup, "DELETE FROM publication WHERE publication_id LIKE 'PMID:88000_'")
    DBI::dbExecute(setup, "DELETE FROM phenotype_list WHERE phenotype_id LIKE 'HP:880000_'")
    DBI::dbExecute(setup, "DELETE FROM variation_ontology_list WHERE vario_id LIKE 'VariO:880_'")
    DBI::dbExecute(setup, "DELETE FROM `user` WHERE user_id BETWEEN 880001 AND 880003")
  }
  cleanup()
  withr::defer({
    cleanup()
    DBI::dbDisconnect(setup)
  }, envir = frame)
  list(conn = setup, seeds = lapply(entity_ids, curation_seed, conn = setup))
}

#' Run `fn(pool)` in a forked process with its own connections
#'
#' Collect the result with parallel::mccollect().
curation_in_child <- function(fn) {
  parallel::mcparallel({
    config <- get_test_config()
    pool <- pool::dbPool(
      RMariaDB::MariaDB(), dbname = config$dbname, host = config$host, user = config$user,
      password = config$password, port = as.integer(config$port)
    )
    result <- fn(pool)
    pool::poolClose(pool)
    result
  }, silent = TRUE)
}
