# A worker of the previous release can finish a snapshot after an upgrade. It then
# stamps the current source version on results of its old code. Only the snapshot
# schema version shows the difference, so REST and MCP must both reject the row,
# and the next request must start a rebuild.

library(testthat)

source_api_file("functions/db-helpers.R", local = FALSE, envir = globalenv())
source_api_file("functions/analysis-snapshot-presets.R", local = FALSE, envir = globalenv())
source_api_file("functions/analysis-snapshot-repository.R", local = FALSE, envir = globalenv())
source_api_file("services/analysis-snapshot-service.R", local = FALSE, envir = globalenv())
source_api_file("services/analysis-snapshot-refresh-service.R", local = FALSE, envir = globalenv())

seed_schema_version_manifests <- function(conn, schema_version) {
  for (preset in analysis_snapshot_supported_presets()) {
    key <- analysis_snapshot_normalize_params(preset$analysis_type, preset$params)
    DBI::dbExecute(
      conn,
      "DELETE FROM analysis_snapshot_manifest WHERE analysis_type = ? AND parameter_hash = ?",
      params = list(key$analysis_type, key$parameter_hash)
    )
    DBI::dbExecute(
      conn,
      "INSERT INTO analysis_snapshot_manifest
         (analysis_type, parameter_hash, schema_version, data_class, status, public_ready,
          generated_at, activated_at, stale_after, source_data_version, parameters_json,
          input_hash, payload_hash)
       SELECT ?, ?, ?, 'curated_derived_analysis', 'public_ready', 1,
              UTC_TIMESTAMP(), UTC_TIMESTAMP(), UTC_TIMESTAMP() + INTERVAL 1 DAY,
              sv.source_data_version, '{}', REPEAT('0', 64), REPEAT('0', 64)
         FROM mcp_public_analysis_source_version sv",
      params = list(key$analysis_type, key$parameter_hash, schema_version)
    )
  }
}

schema_version_status <- function(conn) {
  service_analysis_snapshot_status(conn = conn)$summary
}

mcp_manifest_count <- function(conn) {
  as.integer(DBI::dbGetQuery(conn, "SELECT COUNT(*) AS n FROM mcp_public_analysis_manifest")$n)
}

test_that("a late snapshot of the previous release is rejected and rebuilt", {
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    if (!DBI::dbExistsTable(conn, "mcp_public_analysis_manifest")) {
      testthat::skip("the MCP projections are not in the test database")
    }
    DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 0")
    presets <- vapply(
      analysis_snapshot_supported_presets(), `[[`, character(1), "analysis_type"
    )
    seed_schema_version_manifests(conn, "1.2")

    submitted <- character()
    # The job queue is replaced; the decision which presets need a job is not.
    rebuild <- function(...) {
      service_analysis_snapshot_submit_refresh(
        ...,
        conn = conn,
        submit_fn = function(request_payload, ...) {
          submitted <<- c(submitted, request_payload$analysis_type)
          list(job = data.frame(job_id = "job"), duplicate = FALSE)
        }
      )
    }
    read <- suppressMessages(service_analysis_snapshot_read(
      "phenotype_correlations", list(),
      repo_get_public = function(...) analysis_snapshot_get_public(..., conn = conn),
      on_stale_refresh = function(type) {
        service_analysis_snapshot_selfheal_on_serve(
          type,
          submit_fn = rebuild, enabled_fn = function() TRUE,
          state = new.env(parent = emptyenv())
        )
      }
    ))

    expect_equal(read$status, 503L)
    expect_equal(read$body$code, "schema_version_mismatch")
    expect_match(read$body$message, "different SysNDD release", fixed = TRUE)
    expect_setequal(submitted, presets)
    expect_equal(schema_version_status(conn)$mismatch, length(presets))
    expect_equal(mcp_manifest_count(conn), 0L)

    # The same rows, stamped by a worker of this release, are current everywhere.
    seed_schema_version_manifests(conn, ANALYSIS_SNAPSHOT_SCHEMA_VERSION)
    expect_equal(schema_version_status(conn)$available, length(presets))
    expect_equal(mcp_manifest_count(conn), length(presets))
  })
})
