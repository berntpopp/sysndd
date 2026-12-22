# tests/testthat/test-integration-public-statistics-cache.R
#
# The home-page statistics are cached. Any change of the public data has to show
# up in the next request, without help from the code that made the change, and
# without emptying the cache other functions use.

library(testthat)
suppressPackageStartupMessages({
  library(dplyr)
  library(tidyr)
  library(stringr)
})

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/db-helpers.R", local = FALSE)
source_api_file("functions/filter-parser.R", local = FALSE)
source_api_file("functions/response-helpers.R", local = FALSE)
source_api_file("functions/filter-apply.R", local = FALSE)
source_api_file("functions/endpoint-functions.R", local = FALSE)
source_api_file("functions/public-statistics-cache.R", local = FALSE)

with_public_entities <- function(code) {
  with_test_db_transaction({
    con <- getOption(".test_db_con")
    insert_public_entities(con)
    code(con)
  })
}

test_that("every change of a public entity changes the data version", {
  with_public_entities(function(con) {
    versions <- public_entity_data_version(con)
    expect_equal(public_entity_data_version(con), versions)

    changes <- c(
      approval = "UPDATE ndd_entity_status SET category_id = 1 WHERE status_id = 990003",
      deactivation = "UPDATE ndd_entity SET is_active = 0 WHERE entity_id = 990002",
      reactivation = "UPDATE ndd_entity SET is_active = 1 WHERE entity_id = 990002",
      rename = "UPDATE ndd_entity SET disease_ontology_id_version = 'OMIM:999002_1' WHERE entity_id = 990004",
      withdrawal = "UPDATE ndd_entity_status SET status_approved = 0, is_active = 0 WHERE status_id = 990005",
      symbol = "UPDATE non_alt_loci_set SET symbol = 'FXB9' WHERE hgnc_id = 'HGNC:99002'",
      inheritance = "UPDATE mode_of_inheritance_list SET inheritance_filter = 'X-linked' WHERE hpo_mode_of_inheritance_term = 'HP:9990006'",
      category = "UPDATE ndd_entity_status_categories_list SET category = 'Definite' WHERE category_id = 1"
    )
    for (change in names(changes)) {
      expect_gt(DBI::dbExecute(con, changes[[change]]), 0)
      version <- public_entity_data_version(con)
      # A reactivated entity restores the earlier rows, so the version may repeat.
      if (change != "reactivation") {
        expect_false(version %in% versions, info = change)
      }
      versions <- c(versions, version)
    }
  })
})

test_that("the data version covers every column of the view", {
  with_public_entities(function(con) {
    expect_setequal(PUBLIC_ENTITY_VERSION_COLUMNS, DBI::dbListFields(con, "ndd_entity_view"))
  })
})

test_that("an approval shows up in the cached statistics at once", {
  with_public_entities(function(con) {
    fn_env <- environment(generate_stat_tibble)
    had_pool <- exists("pool", envir = fn_env, inherits = FALSE)
    old_pool <- if (had_pool) base::get("pool", envir = fn_env)
    assign("pool", con, envir = fn_env)
    withr::defer(if (had_pool) assign("pool", old_pool, envir = fn_env) else rm("pool", envir = fn_env))

    cached <- memoise_public_statistics(
      function() public_entity_data_version(con),
      version_max_age = 0
    )$generate_stat_tibble_mem
    definitive <- function() {
      stats <- cached(type = "entity")$data
      as.integer(sum(stats$n[stats$category == "Definitive"]))
    }

    before <- definitive()
    expect_true(memoise::has_cache(cached)(type = "entity"))
    # svc_approval_status_approve() makes this change; it knows nothing of the cache.
    DBI::dbExecute(con, "UPDATE ndd_entity_status SET category_id = 1 WHERE status_id = 990003")
    expect_false(memoise::has_cache(cached)(type = "entity"))
    expect_equal(definitive(), before + 1L)
  })
})

test_that("the data version is read once for requests that arrive together", {
  reads <- 0L
  read_version <- function() {
    reads <<- reads + 1L
    "v1"
  }
  cached <- memoise_public_statistics(read_version, version_max_age = 60)
  memoise::has_cache(cached$generate_stat_tibble_mem)(type = "gene")
  memoise::has_cache(cached$generate_stat_tibble_mem)(type = "entity")
  memoise::has_cache(cached$generate_gene_news_tibble_mem)(5)
  expect_equal(reads, 1L)
  expect_lte(formals(memoise_public_statistics)$version_max_age, 5)
})

test_that("the statistics have a cache of their own", {
  env <- new.env(parent = globalenv())
  for (name in c(
    "generate_stat_tibble", "generate_gene_news_tibble", "nest_gene_tibble", "generate_tibble_fspec",
    "gen_string_clust_obj", "gen_mca_clust_obj", "gen_network_edges", "generate_phenotype_correlations",
    "read_log_files", "nest_pubtator_gene_tibble"
  )) {
    assign(name, eval(bquote(function(x = 1) paste(.(name), x))), envir = env)
  }
  source_api_file("functions/public-statistics-cache.R", local = FALSE, envir = env)
  source_api_file("bootstrap/init_cache.R", local = FALSE, envir = env)
  env$public_entity_data_version <- function() "v1"
  cached <- env$bootstrap_init_memoised(cache_dir = withr::local_tempdir())

  cached$gen_string_clust_obj_mem()
  cached$generate_stat_tibble_mem()
  cached$generate_gene_news_tibble_mem()
  expect_true(memoise::has_cache(cached$generate_stat_tibble_mem)())
  memoise::forget(cached$generate_stat_tibble_mem)
  expect_true(memoise::has_cache(cached$gen_string_clust_obj_mem)())
})

test_that("no API code empties the shared cache through memoise::forget()", {
  dirs <- file.path(get_api_dir(), c("bootstrap", "core", "endpoints", "functions", "services"))
  files <- c(list.files(dirs, pattern = "\\.R$", full.names = TRUE), list.files(get_api_dir(), "^start_.*\\.R$", full.names = TRUE))
  calls <- unlist(lapply(files, function(f) {
    code <- sub("#.*", "", readLines(f, warn = FALSE))
    if (any(grepl("\\bforget\\(", code))) basename(f)
  }))
  expect_null(calls)
})
