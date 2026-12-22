# Operator repair of stored release archives that hold a zlib stream.
#
# Rows are written inside with_test_db_transaction() and rolled back; the repair
# issues single statements on the connection it is given, so it does not open a
# transaction of its own.

library(testthat)
library(DBI)

if (!exists("analysis_snapshot_canonical_json", mode = "function")) {
  source_api_file("functions/analysis-snapshot-presets.R", local = FALSE)
}
source_api_file("functions/analysis-snapshot-release-manifest.R", local = FALSE)
source_api_file("functions/analysis-snapshot-release-repository.R", local = FALSE)
source_api_file("functions/analysis-snapshot-release-bundle-repair.R", local = FALSE)

.repair_files <- list(
  "manifest.json" = charToRaw("{\"release_id\":\"fixture\"}"),
  "functional_clusters/payload.json" = charToRaw("{\"clusters\":[1,2]}")
)

.repair_tar <- function(files = .repair_files) {
  memDecompress(analysis_release_build_tar_gz(files), type = "gzip")
}

.repair_hashes <- function(files = .repair_files) {
  vapply(files, analysis_release_sha256, character(1))
}

.repair_insert <- function(conn, release_id, bundle, files = .repair_files,
                           bundle_sha256 = analysis_release_sha256(bundle)) {
  DBI::dbExecute(
    conn,
    "INSERT INTO analysis_snapshot_release
       (release_id, status, manifest_schema_version, content_digest, manifest_sha256,
        bundle_sha256, bundle_gzip, bundle_bytes, file_count, total_bytes)
     VALUES (?, 'published', '1.0', REPEAT('c', 64), REPEAT('d', 64), ?, ?, ?, ?, 0)",
    params = list(release_id, bundle_sha256, list(bundle), length(bundle), length(files))
  )
  for (path in names(files)) {
    DBI::dbExecute(
      conn,
      "INSERT INTO analysis_snapshot_release_file
         (release_id, file_path, content_sha256, byte_size, content_gzip)
       VALUES (?, ?, ?, ?, ?)",
      params = list(
        release_id, path, analysis_release_sha256(files[[path]]), length(files[[path]]),
        list(memCompress(files[[path]], type = "gzip"))
      )
    )
  }
}

.repair_skip_without_schema <- function(conn) {
  if (!DBI::dbExistsTable(conn, "analysis_snapshot_release")) {
    testthat::skip("analysis_snapshot_release is not in the test database")
  }
}

test_that("a zlib archive converts to gzip with the same files", {
  tar_bytes <- .repair_tar()
  zlib <- memCompress(tar_bytes, type = "gzip")
  expect_identical(zlib[[1]], as.raw(0x78))

  result <- analysis_release_convert_bundle(zlib, analysis_release_sha256(zlib), .repair_hashes())
  expect_identical(result$status, "repairable")
  expect_true(analysis_release_is_gzip(result$bytes))
  expect_identical(memDecompress(result$bytes, type = "gzip"), tar_bytes)
  expect_identical(result$sha256, analysis_release_sha256(result$bytes))
})

test_that("an archive that cannot be vouched for is refused", {
  zlib <- memCompress(.repair_tar(), type = "gzip")
  sha <- analysis_release_sha256(zlib)

  expect_identical(
    analysis_release_convert_bundle(zlib, strrep("0", 64), .repair_hashes())$status, "refused"
  )
  tampered <- .repair_hashes()
  tampered[["manifest.json"]] <- strrep("0", 64)
  expect_match(
    analysis_release_convert_bundle(zlib, sha, tampered)$reason,
    "do not match analysis_snapshot_release_file"
  )
  expect_identical(
    analysis_release_convert_bundle(zlib, sha, .repair_hashes()[1])$status, "refused"
  )
  junk <- charToRaw("not an archive")
  expect_match(
    analysis_release_convert_bundle(junk, analysis_release_sha256(junk), .repair_hashes())$reason,
    "neither gzip nor zlib"
  )
})

test_that("the repair reports by default, writes with apply, and is idempotent", {
  skip_if_no_test_db()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    .repair_skip_without_schema(conn)
    zlib <- memCompress(.repair_tar(), type = "gzip")
    gzip <- analysis_release_build_tar_gz(.repair_files)
    .repair_insert(conn, "asr_repairzlib", zlib)
    .repair_insert(conn, "asr_repairgzip", gzip)
    .repair_insert(conn, "asr_repairbad", zlib, bundle_sha256 = strrep("0", 64))
    pick <- function(report, id) report[report$release_id == id, ]

    dry <- analysis_release_repair_bundles(conn)
    expect_identical(pick(dry, "asr_repairzlib")$status, "repairable")
    expect_identical(pick(dry, "asr_repairgzip")$status, "gzip")
    expect_identical(pick(dry, "asr_repairbad")$status, "refused")
    expect_identical(analysis_release_get_bundle("asr_repairzlib", conn = conn)$bytes, zlib)

    before <- DBI::dbGetQuery(conn, "SELECT manifest_sha256, content_digest
        FROM analysis_snapshot_release WHERE release_id = 'asr_repairzlib'")
    applied <- analysis_release_repair_bundles(conn, apply = TRUE)
    expect_identical(pick(applied, "asr_repairzlib")$status_after, "repaired")
    expect_identical(pick(applied, "asr_repairbad")$status_after, "refused")

    served <- analysis_release_get_bundle("asr_repairzlib", conn = conn)
    expect_true(analysis_release_is_gzip(served$bytes))
    expect_identical(analysis_release_sha256(served$bytes), served$sha256)
    expect_identical(served$sha256, pick(applied, "asr_repairzlib")$new_sha256)
    row <- DBI::dbGetQuery(conn, "SELECT manifest_sha256, content_digest, bundle_bytes
        FROM analysis_snapshot_release WHERE release_id = 'asr_repairzlib'")
    expect_equal(as.numeric(row$bundle_bytes), length(served$bytes))
    expect_identical(row[c("manifest_sha256", "content_digest")], before)
    expect_identical(analysis_release_get_bundle("asr_repairgzip", conn = conn)$bytes, gzip)

    again <- analysis_release_repair_bundles(conn, apply = TRUE)
    expect_identical(pick(again, "asr_repairzlib")$status_after, "gzip")
    expect_identical(analysis_release_get_bundle("asr_repairzlib", conn = conn)$bytes, served$bytes)
  })
})
