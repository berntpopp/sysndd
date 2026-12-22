# tests/testthat/test-integration-async-job-submission.R
#
# Submission, duplicate detection, cancellation and status reads of durable jobs
# against the real tables. Rollback is not possible: the services open their own
# transactions on the global pool, and MySQL has no nested transactions. Each
# test removes the rows it created instead.

library(testthat)
library(withr)
library(dplyr)

job_submission_env <- function(envir = parent.frame()) {
  skip_if_no_test_db()
  con <- get_test_db_connection()
  if (!DBI::dbExistsTable(con, "async_jobs")) {
    DBI::dbDisconnect(con)
    skip("async_jobs table missing")
  }
  existing <- DBI::dbGetQuery(con, "SELECT job_id FROM async_jobs")$job_id

  env <- new.env(parent = globalenv())
  config <- get_test_config()[c("dbname", "host", "user", "password", "port")]
  env$pool <- do.call(pool::dbPool, c(list(RMariaDB::MariaDB(), minSize = 1, maxSize = 2), config))
  had_pool <- exists("pool", envir = .GlobalEnv, inherits = FALSE)
  old_pool <- if (had_pool) base::get("pool", envir = .GlobalEnv)
  assign("pool", env$pool, envir = .GlobalEnv)

  for (file in c(
    "functions/db-helpers.R", "functions/async-job-db-config.R", "functions/async-job-progress.R",
    "functions/async-job-repository-helpers.R", "functions/async-job-repository.R",
    "functions/async-job-service.R", "functions/job-progress.R", "functions/job-manager.R",
    "functions/clustering-gene-universe.R", "functions/analyses-functions.R",
    "functions/syndromicity-registry.R",
    "functions/syndromicity-classify.R", "functions/analysis-phenotype-mca-prep.R",
    "functions/analysis-phenotype-functions.R", "functions/async-job-provider-handlers.R",
    "functions/async-job-maintenance-handlers.R", "functions/async-job-handlers.R",
    "services/job-query-endpoint-service.R", "services/job-functional-submission-service.R",
    "services/job-phenotype-submission-service.R", "services/backup-endpoint-service.R"
  )) {
    source_api_file(file, local = FALSE, envir = env)
  }
  env$async_job_submit_admission_guard <- function(req, res) list(admitted = TRUE)
  env$async_job_capacity_exceeded <- function(...) FALSE
  env$analysis_string_cache_fingerprint <- function() "fingerprint"
  env$analysis_phenotype_cache_fingerprint <- function() "fingerprint"
  env$clustering_cached_source_data_version <- function(...) "source-version"
  env$gen_string_clust_obj_mem <- memoise::memoise(function(genes, algorithm) stop("not called"))
  env$gen_mca_clust_obj_mem <- memoise::memoise(function(matrix) stop("not called"))
  env$test_con <- con

  withr::defer(
    {
      jobs <- DBI::dbGetQuery(con, "SELECT job_id FROM async_jobs")$job_id
      for (job_id in setdiff(jobs, existing)) {
        DBI::dbExecute(con, "DELETE FROM async_jobs WHERE job_id = ?", params = list(job_id))
      }
      DBI::dbDisconnect(con)
      pool::poolClose(env$pool)
      if (had_pool) assign("pool", old_pool, envir = .GlobalEnv) else rm("pool", envir = .GlobalEnv)
    },
    envir = envir
  )
  env
}

fake_response <- function() {
  res <- new.env()
  res$status <- 200L
  res$headers <- list()
  res$setHeader <- function(name, value) res$headers[[name]] <- value
  res
}

stored_payload <- function(env, job_id) {
  jsonlite::fromJSON(DBI::dbGetQuery(
    env$test_con, "SELECT request_payload_json AS p FROM async_jobs WHERE job_id = ?",
    params = list(job_id)
  )$p)
}

test_that("a repeated functional clustering submission is reported as a duplicate", {
  env <- job_submission_env()
  req <- list(argsBody = list(genes = list("HGNC:900001", "HGNC:900002"), algorithm = "walktrap"))

  first <- env$svc_job_submit_functional_clustering(req, fake_response())
  res <- fake_response()
  second <- env$svc_job_submit_functional_clustering(req, res)

  expect_equal(res$status, 409)
  expect_equal(second$existing_job_id, first$job_id)
  # The row holds the request, not copies of lookup tables.
  expect_setequal(names(stored_payload(env, first$job_id)), c("genes", "algorithm", "provenance"))
})

test_that("a repeated phenotype clustering submission is reported as a duplicate", {
  env <- job_submission_env()
  env$generate_phenotype_cluster_input <- function(categories) {
    list(matrix = data.frame(a = "yes"), entity_gene_map = tibble::tibble())
  }

  first <- env$svc_job_submit_phenotype_clustering(list(), fake_response())
  res <- fake_response()
  second <- env$svc_job_submit_phenotype_clustering(list(), res)

  expect_equal(res$status, 409)
  expect_equal(second$existing_job_id, first$job_id)
  expect_equal(stored_payload(env, first$job_id)$categories, "Definitive")
  expect_setequal(names(stored_payload(env, first$job_id)), c("categories", "provenance"))
})

test_that("a cached functional clustering is stored once, whoever asks for it", {
  env <- job_submission_env()
  env$gen_string_clust_obj_mem <- memoise::memoise(function(genes, algorithm) {
    tibble::tibble(cluster = 1L, term_enrichment = list(tibble::tibble(category = "HPO")))
  })
  env$gen_string_clust_obj_mem(c("HGNC:900001", "HGNC:900002"), algorithm = "leiden")
  source_version <- "version-1"
  env$clustering_cached_source_data_version <- function(...) source_version
  submit <- function(genes) {
    env$svc_job_submit_functional_clustering(
      list(argsBody = list(genes = as.list(genes))), fake_response()
    )$job_id
  }

  first <- submit(c("HGNC:900001", "HGNC:900002"))
  expect_equal(submit(c("HGNC:900001", "HGNC:900002")), first)
  # Order and repetitions do not change the clustering.
  expect_equal(submit(c("HGNC:900002", "HGNC:900001", "HGNC:900002")), first)

  # New source data, a job that did not complete, and a deleted job are no match.
  source_version <- "version-2"
  third <- submit(c("HGNC:900001", "HGNC:900002"))
  expect_false(third == first)
  DBI::dbExecute(env$test_con, "UPDATE async_jobs SET status = 'failed' WHERE job_id = ?", params = list(third))
  fourth <- submit(c("HGNC:900001", "HGNC:900002"))
  expect_false(fourth %in% c(first, third))
  DBI::dbExecute(env$test_con, "DELETE FROM async_jobs WHERE job_id = ?", params = list(fourth))
  expect_false(submit(c("HGNC:900001", "HGNC:900002")) %in% c(first, third, fourth))

  result <- env$get_job_status(first, result_mode = "full")
  expect_equal(result$status, "completed")
  expect_equal(result$result$meta$cluster_count, 1L)
})

test_that("a cached phenotype clustering is stored once per state of its input", {
  env <- job_submission_env()
  symbol <- "GENE11"
  env$generate_phenotype_cluster_input <- function(categories) {
    list(
      matrix = data.frame(a = "yes", row.names = "11"),
      entity_gene_map = tibble::tibble(entity_id = 11L, hgnc_id = "HGNC:11", symbol = symbol)
    )
  }
  env$gen_mca_clust_obj_mem <- memoise::memoise(function(matrix) {
    tibble::tibble(cluster = 1L, identifiers = list(tibble::tibble(entity_id = "11")))
  })
  env$gen_mca_clust_obj_mem(env$generate_phenotype_cluster_input()$matrix)
  submit <- function() env$svc_job_submit_phenotype_clustering(list(), fake_response())$job_id

  first <- submit()
  used <- function() {
    DBI::dbGetQuery(env$test_con, "SELECT updated_at FROM async_jobs WHERE job_id = ?", params = list(first))$updated_at
  }
  DBI::dbExecute(
    env$test_con, "UPDATE async_jobs SET updated_at = NOW() - INTERVAL 80 DAY WHERE job_id = ?",
    params = list(first)
  )
  before <- used()
  expect_equal(submit(), first)
  # Counts as used, so the daily cleanup does not delete a job just handed out.
  expect_gt(as.numeric(difftime(used(), before, units = "days")), 79)

  symbol <- "RENAMED11"
  renamed <- submit()
  expect_false(renamed == first)
  expect_equal(
    env$get_job_status(renamed, result_mode = "full")$result$identifiers[[1]]$symbol, "RENAMED11"
  )
})

test_that("jobs keep the user who submitted them", {
  env <- job_submission_env()
  user_id <- DBI::dbGetQuery(env$test_con, "SELECT user_id FROM user LIMIT 1")$user_id
  if (length(user_id) == 0L) {
    DBI::dbExecute(env$test_con, "INSERT INTO user (user_name, email) VALUES ('job-owner-test', 'job-owner@example.org')")
    user_id <- DBI::dbGetQuery(env$test_con, "SELECT user_id FROM user WHERE user_name = 'job-owner-test'")$user_id
    withr::defer({
      DBI::dbExecute(env$test_con, "UPDATE async_jobs SET submitted_by = NULL WHERE submitted_by = ?", params = list(user_id))
      DBI::dbExecute(env$test_con, "DELETE FROM user WHERE user_name = 'job-owner-test'")
    })
  }
  env$generate_phenotype_cluster_input <- function(categories) {
    list(matrix = data.frame(a = "yes"), entity_gene_map = tibble::tibble())
  }
  source_api_file("services/job-maintenance-submission-service.R", local = FALSE, envir = env)
  source_api_file("services/admin-publication-refresh-endpoint-service.R", local = FALSE, envir = env)
  source_api_file("services/admin-ontology-endpoint-service.R", local = FALSE, envir = env)
  source_api_file("services/publication-admin-endpoint-service.R", local = FALSE, envir = env)
  # Maintenance jobs run one at a time per type; other tests may have left one queued.
  env$async_job_service_duplicate_by_type <- function(...) list(duplicate = FALSE)
  req <- list(user_id = as.integer(user_id))
  submitted <- list(
    env$svc_job_submit_phenotype_clustering(req, fake_response()),
    env$svc_job_submit_ontology_update(fake_response(), submitted_by = req$user_id),
    env$svc_job_submit_hgnc_update(fake_response(), submitted_by = req$user_id),
    env$svc_job_submit_comparisons_update(fake_response(), submitted_by = req$user_id),
    env$svc_admin_ontology_update_async(req, fake_response(), env$pool),
    env$svc_admin_publication_refresh_submit(
      c(req, list(body = list(pmids = list("PMID:900001")))), fake_response()
    ),
    env$svc_publication_pubtator_update_submit(req, fake_response(), "query", 1L, FALSE, "hash-900001")
  )
  for (job in submitted) {
    expect_type(job$job_id, "character")
    row <- DBI::dbGetQuery(
      env$test_con, "SELECT job_type, submitted_by FROM async_jobs WHERE job_id = ?",
      params = list(job$job_id)
    )
    expect_equal(row$submitted_by, req$user_id, info = row$job_type)
  }

  # The endpoints hand the id over.
  endpoints <- vapply(c("jobs_endpoints.R", "admin_endpoints.R"), function(file) {
    paste(readLines(file.path(get_api_dir(), "endpoints", file), warn = FALSE), collapse = "\n")
  }, character(1))
  calls <- unlist(regmatches(endpoints, gregexpr("svc_job_submit_[a-z]+_update\\([^)]*\\)", endpoints)))
  expect_length(calls, 4L)
  expect_true(all(grepl("submitted_by = req$user_id", calls, fixed = TRUE)))
})

test_that("a job queued by the previous release runs from its stored payload", {
  env <- job_submission_env()
  source_api_file("functions/async-job-worker.R", local = FALSE, envir = env)
  source_api_file("functions/async-job-worker-loop.R", local = FALSE, envir = env)
  queue <- paste0("old-", substr(uuid::UUIDgenerate(), 1, 8))
  # The payload as the previous release built and encoded it: whole tables.
  enqueue <- function(job_type, payload) {
    job_id <- uuid::UUIDgenerate()
    json <- as.character(jsonlite::toJSON(
      payload, auto_unbox = TRUE, null = "null", dataframe = "rows", POSIXt = "ISO8601"
    ))
    DBI::dbExecute(
      env$test_con,
      "INSERT INTO async_jobs (job_id, job_type, queue_name, request_hash, request_payload_json)
       VALUES (?, ?, ?, SHA2(?, 256), ?)",
      params = list(job_id, job_type, queue, job_id, json)
    )
    job_id
  }
  phenotype_job <- enqueue("phenotype_clustering", list(
    ndd_entity_view_tbl = tibble::tibble(
      entity_id = c(11L, 22L, 33L),
      hgnc_id = c("HGNC:11", "HGNC:22", "HGNC:33"),
      symbol = c("GENE11", "GENE22", "GENE33"),
      disease_ontology_name = c("one", NA, "three"),
      hpo_mode_of_inheritance_term_name = c("Autosomal dominant inheritance", "Autosomal recessive inheritance", NA),
      category = c("Definitive", "Definitive", "Limited"),
      ndd_phenotype = c(1L, 1L, 1L),
      ndd_phenotype_word = "Yes"
    ),
    ndd_entity_review_tbl = tibble::tibble(review_id = c(101L, 202L, 303L)),
    ndd_review_phenotype_connect_tbl = tibble::tibble(
      review_id = c(101L, 202L, 303L), entity_id = c(11L, 22L, 33L), modifier_id = 1L,
      phenotype_id = c("HP:0001250", "HP:0004322", "HP:0001250")
    ),
    modifier_list_tbl = tibble::tibble(modifier_id = 1L, modifier_name = "present"),
    phenotype_list_tbl = tibble::tibble(
      phenotype_id = c("HP:0001250", "HP:0004322"), HPO_term = c("Seizure", "Short stature")
    ),
    id_phenotype_ids = c("HP:0001249", "HP:0001256"),
    categories = "Definitive"
  ))
  functional_job <- enqueue("clustering", list(
    genes = c("HGNC:11", "HGNC:22"), algorithm = "leiden",
    category_links = tibble::tibble(value = "HPO", link = "https://example.org/hpo/"),
    string_id_table = tibble::tibble(hgnc_id = c("HGNC:11", "HGNC:22"), STRING_id = c("s1", "s2"))
  ))

  # The clustering itself is replaced; everything around it is the real code.
  clustered <- NULL
  env$gen_mca_clust_obj <- function(matrix) {
    clustered <<- matrix
    tibble::tibble(cluster = 1L, identifiers = list(tibble::tibble(entity_id = rownames(matrix))))
  }
  env$gen_string_clust_obj <- function(genes, algorithm, string_id_table) {
    expect_equal(string_id_table$STRING_id, c("s1", "s2"))
    tibble::tibble(cluster = 1L, term_enrichment = list(tibble::tibble(category = "HPO")))
  }
  state <- env$async_job_worker_state()
  config <- list(
    worker_id = "old-payload-test", hostname = "test", lease_seconds = 60L, job_run_lease_seconds = 60L,
    queues = queue
  )
  for (i in 1:2) {
    claimed <- env$async_job_worker_claim_once(state, config)
    env$async_job_worker_run_claimed_job(claimed, state, config, heartbeat_start_fn = function(...) NULL)
  }

  phenotype <- env$get_job_status(phenotype_job, result_mode = "full")
  expect_equal(phenotype$status, "completed", info = phenotype$error$message)
  expect_equal(rownames(clustered), c("11", "22"))
  expect_equal(phenotype$result$identifiers[[1]]$symbol, c("GENE11", "GENE22"))
  functional <- env$get_job_status(functional_job, result_mode = "full")
  expect_equal(functional$status, "completed", info = functional$error$message)
  expect_equal(functional$result$categories$link, "https://example.org/hpo/")
})

test_that("the clustering handlers run from the small payloads", {
  env <- job_submission_env()
  env$create_async_job_progress_reporter <- function(...) function(...) NULL
  job <- tibble::tibble(job_id = "job")

  env$gen_string_clust_obj <- function(genes, algorithm, string_id_table = NULL) {
    expect_null(string_id_table)
    tibble::tibble(cluster = 1L, term_enrichment = list(tibble::tibble(category = "HPO")))
  }
  functional <- env$async_job_handler_registry$clustering$run(
    job, list(genes = "HGNC:1", algorithm = "leiden"), NULL, list()
  )
  expect_match(functional$categories$link, "hpo.jax.org")

  env$generate_phenotype_cluster_input <- function(categories) {
    expect_equal(categories, "Definitive")
    list(
      matrix = data.frame(a = "yes", row.names = "11"),
      entity_gene_map = tibble::tibble(entity_id = 11L, hgnc_id = "HGNC:11", symbol = "GENE11")
    )
  }
  env$gen_mca_clust_obj <- function(matrix) {
    tibble::tibble(cluster = 1L, identifiers = list(tibble::tibble(entity_id = "11")))
  }
  phenotype <- env$async_job_handler_registry$phenotype_clustering$run(
    job, list(categories = "Definitive"), NULL, list()
  )
  expect_equal(phenotype$identifiers[[1]]$symbol, "GENE11")
})

test_that("a second backup is refused although its file name differs", {
  env <- job_submission_env()
  first <- env$svc_backup_create(list(), fake_response())
  DBI::dbExecute(
    env$test_con,
    "UPDATE async_jobs SET request_payload_json = JSON_SET(request_payload_json, '$.backup_filename', 'other.sql')
     WHERE job_id = ?", params = list(first$job_id)
  )

  res <- fake_response()
  second <- env$svc_backup_create(list(), res)

  expect_equal(res$status, 409)
  expect_equal(second$existing_job_id, first$job_id)
})

test_that("status and history reads leave the request payload in the database", {
  env <- job_submission_env()
  job <- env$async_job_service_submit("hgnc_update", list(marker = "large"))$job
  job_id <- job$job_id[[1]]

  expect_false("request_payload_json" %in% names(env$async_job_service_status(job_id)))
  expect_false("request_payload_json" %in% names(env$async_job_service_history(limit = 1)))
  expect_true(
    "request_payload_json" %in% names(env$async_job_repository_get(job_id, include_payload = TRUE))
  )
  claimed <- env$async_job_repository_claim_next(
    worker_id = "test", worker_hostname = "test", worker_pid = 1L, lease_seconds = 60L,
    queues = env$async_job_queue_for_type("hgnc_update")
  )
  expect_equal(claimed$job_id[[1]], job_id)
  expect_match(claimed$request_payload_json[[1]], "large")
})

test_that("a claimed job without progress yet reports a readable step", {
  env <- job_submission_env()
  job_id <- env$async_job_service_submit("hgnc_update", list())$job$job_id[[1]]
  DBI::dbExecute(
    env$test_con, "UPDATE async_jobs SET status = 'running', started_at = CURRENT_TIMESTAMP(6) WHERE job_id = ?",
    params = list(job_id)
  )

  status <- env$get_job_status(job_id)

  expect_equal(status$status, "running")
  expect_false(is.na(status$step))
  expect_true(nzchar(status$step))
})

test_that("a failed progress write is logged and does not end the job", {
  env <- job_submission_env()
  env$async_job_worker_set_claim_context(list(job_id = "job", claim_token = "token"), list(lease_seconds = 60L))
  withr::defer(env$async_job_worker_clear_claim_context())
  env$async_job_repository_update_progress <- function(...) stop("server has gone away")

  report <- env$create_progress_reporter("job", throttle_seconds = 0)

  expect_message(report("step", "Working", current = 1, total = 2), "server has gone away")
})

# --- Administrator cancel endpoint ------------------------------------------

cancel_router <- function(env) {
  env$require_role <- function(req, res, min_role) {
    if (!identical(req$HTTP_X_TEST_ROLE, min_role)) {
      res$status <- 403
      stop("Forbidden")
    }
    invisible(TRUE)
  }
  router <- plumber::pr(file.path(get_api_dir(), "endpoints", "jobs_endpoints.R"), envir = env)
  plumber::pr_set_error(router, function(req, res, err) list(error = conditionMessage(err)))
  function(job_id, role = "Administrator") {
    req <- new.env()
    req$REQUEST_METHOD <- "POST"
    req$PATH_INFO <- paste0("/", job_id, "/cancel")
    req$QUERY_STRING <- ""
    req$HTTP_X_TEST_ROLE <- role
    req$rook.input <- list(read_lines = function() "", read = function() raw(), rewind = function() NULL)
    response <- router$call(req)
    list(status = response$status, body = jsonlite::fromJSON(response$body))
  }
}

test_that("the cancel endpoint reports what happened to the job", {
  skip_if_not_installed("plumber")
  env <- job_submission_env()
  cancel <- cancel_router(env)
  submit <- function(job_type, status) {
    job_id <- env$async_job_service_submit(job_type, list(marker = uuid::UUIDgenerate()))$job$job_id[[1]]
    DBI::dbExecute(
      env$test_con, "UPDATE async_jobs SET status = ? WHERE job_id = ?", params = list(status, job_id)
    )
    job_id
  }

  queued <- submit("clustering", "queued")
  forbidden <- cancel(queued, role = "Curator")
  expect_equal(forbidden$status, 403)
  expect_equal(env$async_job_service_status(queued)$status, "queued")

  expect_equal(cancel(queued)$status, 200)
  expect_equal(env$async_job_service_status(queued)$status, "cancelled")

  running <- cancel(submit("clustering", "running"))
  expect_equal(running$status, 202)
  expect_equal(running$body$status, "cancel_requested")

  restore <- cancel(submit("backup_restore", "running"))
  expect_equal(restore$status, 409)
  expect_equal(restore$body$error, "JOB_NOT_CANCELLABLE")
  expect_equal(restore$body$status, "running")

  finished <- cancel(submit("clustering", "completed"))
  expect_equal(finished$status, 409)
  expect_equal(finished$body$status, "completed")

  expect_equal(cancel(uuid::UUIDgenerate())$status, 404)
})
