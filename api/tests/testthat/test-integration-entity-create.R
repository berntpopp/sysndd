# tests/testthat/test-integration-entity-create.R
#
# `POST /entity/create` from the parsed body down to the rows, against the real
# schema: bad terms and duplicates are answered before anything is written.

library(dplyr)

source_curation_write_stack()
source_api_file("functions/entity-repository.R", local = FALSE)
source_api_file("services/entity-service.R", local = FALSE)
source_api_file("services/entity-creation-service.R", local = FALSE)
source_api_file("services/entity-submission-endpoint-service.R", local = FALSE)

# The test's own transaction is open; the service's becomes a savepoint in it.
# Like the real one, it hides the class of the original error.
db_with_transaction <- function(code, pool_obj = NULL) {
  tryCatch(
    db_with_savepoint_or_transaction(pool_obj, "create_test", code),
    error = function(e) rlang::abort(conditionMessage(e), class = "db_transaction_error")
  )
}

# A free quadruple, by taking it over from a seeded entity.
free_quadruple <- function(conn) {
  f <- curation_seed(conn)
  keys <- curation_publish_entity(conn, f$entity_id)
  DBI::dbExecute(
    conn, "UPDATE ndd_entity SET ndd_phenotype = 0 WHERE entity_id = ?", params = list(f$entity_id)
  )
  f$entity <- list(
    hgnc_id = keys$hgnc_id, disease_ontology_id_version = keys$ontology,
    hpo_mode_of_inheritance_term = "HP:8800009", ndd_phenotype = 1L
  )
  f
}

create <- function(conn, f, synopsis = "New.", phenotypes = NULL, variation = NULL,
                   direct_approval = FALSE) {
  svc_entity_create_finalize(
    create_data = list(
      entity = f$entity,
      review = list(synopsis = synopsis, phenotypes = phenotypes, variation_ontology = variation),
      status = list(category_id = 1L)
    ),
    publications = NULL, direct_approval = direct_approval, user_id = f$curator, pool = conn
  )
}

entity_count <- function(conn, f) {
  DBI::dbGetQuery(
    conn, "SELECT COUNT(*) AS n FROM ndd_entity WHERE hgnc_id = ?", params = list(f$entity$hgnc_id)
  )$n
}

test_that("a valid request stores text and terms as submitted, a repeated term once", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- free_quadruple(conn)
    result <- create(
      conn, f, synopsis = "Patient's 5'-UTR",
      phenotypes = list(paste0("1-", c(f$phenotype_id, f$phenotype_id, f$phenotype_2))) |>
        stats::setNames("value"),
      variation = data.frame(vario_id = f$vario_id, modifier_id = 5L), direct_approval = TRUE
    )
    expect_equal(result$status, 200)
    content <- curation_review_content(conn, result$entry$review_id)
    expect_identical(content$review$synopsis, "Patient's 5'-UTR")
    expect_equal(content$review$is_primary, 1L)
    expect_equal(content$phenotypes$phenotype_id, c(f$phenotype_id, f$phenotype_2))
    expect_equal(content$variation$modifier_id, 5L)
    expect_equal(curation_status(conn, result$entry$status_id)$is_active, 1L)
  })
})

test_that("malformed and unknown terms are a 400 and create nothing", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- free_quadruple(conn)
    bad <- list(
      list(phenotypes = list(value = "HP:0000000 without modifier")),
      list(phenotypes = list(value = "1-HP:0000000")),
      list(phenotypes = list(value = paste0("99-", f$phenotype_id))),
      list(variation = list(value = "1-VariO:0000")),
      list(variation = list(value = "x-VariO:8801"))
    )
    for (terms in bad) {
      expect_error(do.call(create, c(list(conn, f), terms)), class = "error_400")
    }
    expect_equal(entity_count(conn, f), 1L)
  })
})

test_that("duplicates are a 409 that names the entity, active or deactivated", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- free_quadruple(conn)
    f$entity$ndd_phenotype <- 0L

    active <- create(conn, f)
    expect_equal(active$status, 409)
    expect_equal(active$entry$entity_id, f$entity_id)

    # The unique key covers deactivated entities as well.
    DBI::dbExecute(
      conn, "UPDATE ndd_entity SET is_active = 0 WHERE entity_id = ?", params = list(f$entity_id)
    )
    deactivated <- create(conn, f)
    expect_equal(deactivated$status, 409)
    expect_match(deactivated$message, paste0("deactivated entity sysndd:", f$entity_id), fixed = TRUE)
  })
})

test_that("losing a creation race to the unique key is a 409, not a 500", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- free_quadruple(conn)
    f$entity$ndd_phenotype <- 0L
    real_check <- svc_entity_check_duplicate
    checks <- 0L
    svc_entity_check_duplicate <<- function(...) {
      checks <<- checks + 1L
      if (checks == 1L) NULL else real_check(...)
    }
    withr::defer(svc_entity_check_duplicate <<- real_check)

    result <- create(conn, f)
    expect_equal(result$status, 409)
    expect_equal(result$entry$entity_id, f$entity_id)
    expect_equal(entity_count(conn, f), 1L)
  })
})
