# tests/testthat/test-integration-public-read-paths.R
#
# Runs public list, detail and count endpoints against approved entities in the
# real schema.

library(testthat)
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(stringr)
  library(tibble)
})

for (file in c(
  "core/errors.R", "functions/db-helpers.R", "functions/observed-annotations.R",
  "functions/entity-helpers.R", "functions/filter-parser.R", "functions/filter-apply.R",
  "functions/response-helpers.R",
  "functions/response-fields-helpers.R", "functions/pagination-helpers.R", "functions/publication-endpoint-helpers.R",
  "functions/review-repository.R", "functions/endpoint-functions.R",
  "functions/phenotype-endpoint-functions.R", "functions/hash-repository.R",
  "services/entity-read-endpoint-service.R", "services/seo-service.R"
)) {
  source_api_file(file, local = FALSE)
}
generate_tibble_fspec_mem <- generate_tibble_fspec
nest_gene_tibble_mem <- nest_gene_tibble
serializers <- list(json = NULL)
dw <- list(api_base_url = "")

phenotypes <- tibble::tribble(
  ~entity, ~phenotype_id, ~modifier_id,
  1L,      "HP:9991250",  1L, # present
  2L,      "HP:9991250",  3L, # variable
  3L,      "HP:9991250",  4L, # rare
  4L,      "HP:9991250",  5L, # absent
  1L,      "HP:9991251",  2L, # uncertain
  2L,      "HP:9991251",  1L,
  2L,      "HP:9991251",  4L, # the same term twice
  4L,      "HP:9991252",  5L
)
variants <- tibble::tribble(
  ~entity, ~vario_id,    ~modifier_id,
  1L,      "VariO:9901", 1L,
  2L,      "VariO:9901", 1L,
  4L,      "VariO:9901", 5L,
  4L,      "VariO:9902", 5L
)
publications <- tibble::tibble(entity = c(1L, 1L), publication_id = c("PMID:990001", "PMID:990002"))

# The functions read the global `pool`; here that is the file's own binding.
with_public_entities <- function(code) {
  with_test_db_transaction({
    con <- getOption(".test_db_con")
    insert_public_entities(con, phenotypes, variants, publications)
    env <- environment(insert_fixture_marker)
    assign("pool", con, envir = env)
    withr::defer(rm("pool", envir = env))
    code(con)
  })
}
insert_fixture_marker <- function() NULL

endpoint_handler <- function(file, route) {
  path <- file.path(get_api_dir(), "endpoints", file)
  decorator <- grep(paste0("^#\\*\\s+@get\\s+", route, "\\s*$"), readLines(path, warn = FALSE))[[1]]
  parsed <- parse(path, keep.source = TRUE)
  starts <- vapply(attr(parsed, "srcref"), function(s) s[[1]], integer(1))
  eval(parsed[[which(starts > decorator)[[1]]]], envir = new.env(parent = environment(insert_fixture_marker)))
}

fixture_ids <- 990001:990005

test_that("phenotype counts contain what was observed", {
  with_public_entities(function(con) {
    counts <- endpoint_handler("phenotype_endpoints.R", "count")(
      res = list(), filter = "contains(symbol,FX)"
    )
    counts <- setNames(counts$count, counts$phenotype_id)
    expect_equal(as.integer(counts[["HP:9991250"]]), 3L)
    expect_equal(as.integer(counts[["HP:9991251"]]), 1L)
    expect_false("HP:9991252" %in% names(counts))
  })
})

test_that("variant counts and the variant filter of the entity list agree", {
  with_public_entities(function(con) {
    counts <- endpoint_handler("variant_endpoints.R", "count")(res = list(), filter = "contains(symbol,FX)")
    expect_equal(as.integer(counts$count[counts$vario_id == "VariO:9901"]), 2L)
    expect_false("VariO:9902" %in% counts$vario_id)

    list_ids <- function(filter) {
      svc_entity_list_query(filter = filter, pool = con, api_base_url = "", page_size = "all")$data$entity_id
    }
    expect_equal(list_ids("any(vario_id,VariO:9901)"), 990001:990002)
    expect_equal(list_ids("any(vario_id,VariO:9902)"), integer(0))
  })
})

test_that("a renamed modifier id does not change what counts", {
  with_public_entities(function(con) {
    expect_setequal(observed_modifier_ids(con), c(1L, 3L, 4L))
    DBI::dbExecute(con, "UPDATE modifier_list SET modifier_name = 'other'")
    expect_error(observed_modifier_ids(con), "modifier_list defines none of")
  })
})

test_that("the entity list gives the same rows in full and compact mode", {
  with_public_entities(function(con) {
    ids <- function(filter, compact) {
      svc_entity_list_query(
        filter = filter, sort = "-entity_id", compact = compact, pool = con, api_base_url = "", page_size = "all"
      )$data$entity_id
    }
    cases <- list(
      "contains(symbol,fxa1)" = 990003:990001,
      "contains(disease_ontology_name,'(early onset), type 1')" = c(990005L, 990004L, 990001L),
      "contains(disease_ontology_name,borjeson fixture)" = 990003L,
      "contains(symbol,FX),any(category,definitive),lessThan(entry_date,2021-01-01)" = 990002:990001,
      "contains(symbol,FX),not(equals(category,Definitive))" = c(990005L, 990003L),
      "contains(any,FXC3)" = 990005L,
      "contains(symbol,FX),contains(any,[)" = integer(0)
    )
    for (filter in names(cases)) {
      expect_equal(ids(filter, "false"), cases[[filter]], info = filter)
      expect_equal(ids(filter, "true"), cases[[filter]], info = filter)
    }
    for (compact in c("true", "false")) {
      expect_error(ids("contains(symbol,FX),oops(category,x)", compact), class = "error_400")
      expect_error(ids("lessThan(any,5)", compact), class = "error_400")
      expect_error(ids("lessThan(entry_date,abc)", compact), class = "error_400")
    }
  })
})

test_that("a client that narrows the filter keeps a usable cursor", {
  with_public_entities(function(con) {
    page <- function(filter, page_after, compact) {
      svc_entity_list_query(
        filter = filter, page_after = page_after, page_size = "2", compact = compact, pool = con, api_base_url = ""
      )
    }
    for (compact in c("true", "false")) {
      expect_equal(page("contains(symbol,FX)", "990002", compact)$data$entity_id, 990003:990004)
      expect_equal(page("equals(symbol,FXA1),any(category,Definitive)", "990003", compact)$data$entity_id, 990001:990002)
      expect_error(page("contains(symbol,FX)", "123456789", compact), class = "error_400")
    }
    expect_error(svc_entity_list_query(page_size = "abc", pool = con, api_base_url = ""), class = "error_400")
  })
})

test_that("genes can be sorted and filtered by their number of entities", {
  with_public_entities(function(con) {
    handler <- endpoint_handler("gene_endpoints.R", "/")
    genes <- function(filter, sort = "symbol", compact = "false") {
      handler(
        req = list(argsQuery = list()), res = list(), sort = sort, filter = filter, page_size = "all",
        compact = compact
      )$data
    }
    for (compact in c("false", "true")) {
      expect_equal(genes("contains(symbol,FX)", "-entities_count", compact)$symbol[1], "FXA1")
      expect_equal(genes("contains(symbol,FX),greaterThan(entities_count,1)", compact = compact)$symbol, "FXA1")
      expect_equal(genes("contains(symbol,FX),equals(entities_count,1)", compact = compact)$symbol, c("FXB2", "FXC3"))
    }
  })
})

test_that("a cursor whose gene is filtered out opens a page with genes", {
  with_public_entities(function(con) {
    handler <- endpoint_handler("gene_endpoints.R", "/")
    genes <- function(filter, page_after, compact) {
      handler(
        req = list(argsQuery = list()), res = list(), sort = "symbol", filter = filter, page_after = page_after,
        page_size = "2", compact = compact
      )$data$symbol
    }
    for (compact in c("false", "true")) {
      # FXA1 has three entities, more than a page has genes.
      expect_equal(genes("equals(symbol,FXA1)", "FXC3", compact), "FXA1")
      expect_equal(genes("any(symbol,FXA1,FXB2)", "FXC3", compact), c("FXA1", "FXB2"))
    }
  })
})

test_that("SEO pages name only observed phenotypes and variants", {
  with_public_entities(function(con) {
    ids <- function(terms) vapply(terms, function(term) as.character(term$id), character(1))
    first <- svc_seo_entity("990001", conn = con)
    expect_equal(ids(first$hpoTerms), "HP:9991250") # the other one is uncertain
    expect_equal(ids(first$variationTerms), "VariO:9901")
    expect_setequal(ids(svc_seo_entity("990002", conn = con)$hpoTerms), c("HP:9991250", "HP:9991251"))
    absent <- svc_seo_entity("990004", conn = con)
    expect_length(absent$hpoTerms, 0)
    expect_length(absent$variationTerms, 0)
  })
})

test_that("entity detail routes return only what the entity has", {
  with_public_entities(function(con) {
    expect_equal(svc_entity_publications(990001L, FALSE, 990001L, con)$publication_id, c("PMID:990001", "PMID:990002"))
    # Entity 2 has a review without publications, entity 5 no review at all.
    expect_equal(nrow(svc_entity_publications(990002L, FALSE, 990002L, con)), 0L)
    expect_equal(nrow(svc_entity_publications(990005L, FALSE, integer(0), con)), 0L)
    expect_equal(svc_entity_phenotypes(990002L, FALSE, 990002L, con)$phenotype_id, c("HP:9991250", "HP:9991251", "HP:9991251"))
    expect_equal(nrow(svc_entity_phenotypes(990003L, FALSE, 990001L, con)), 0L)
    expect_equal(svc_entity_status(990003L, con)$category, "Limited")
    DBI::dbExecute(con, "UPDATE ndd_entity SET is_active = 0 WHERE entity_id = 990001")
    expect_equal(nrow(svc_entity_publications(990001L, FALSE, 990001L, con)), 0L)
  })
})

test_that("SEO dates follow the last public change", {
  with_public_entities(function(con) {
    DBI::dbExecute(con, "UPDATE ndd_entity_status SET status_date = '2025-06-07' WHERE status_id = 990002")
    routes <- svc_seo_routes(conn = con)
    date_of <- function(list, key, value) {
      Filter(function(x) identical(as.character(x[[key]]), value), list)[[1]]$lastModified
    }
    expect_equal(date_of(routes$genes, "symbol", "FXA1"), "2025-06-07")
    expect_equal(date_of(routes$entities, "entityId", "990002"), "2025-06-07")
    expect_equal(date_of(routes$entities, "entityId", "990001"), "2020-01-10")
    expect_equal(svc_seo_gene("FXA1", conn = con)$lastModified, "2025-06-07")
    expect_equal(svc_seo_entity("990002", conn = con)$lastModified, "2025-06-07")
    # An entity without an approved review has a date too.
    expect_equal(svc_seo_entity("990005", conn = con)$lastModified, "2022-05-10")
  })
})
