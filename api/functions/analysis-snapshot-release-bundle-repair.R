# functions/analysis-snapshot-release-bundle-repair.R
#
# Repair stored release archives that hold a zlib stream instead of gzip.
#
# Releases built before `analysis_release_gzip_bytes()` existed were compressed
# with `memCompress(type = "gzip")`, which emits zlib (RFC 1950). The API serves
# `bundle_gzip` verbatim as `<release_id>.tar.gz`, so those downloads cannot be
# opened with `tar xzf` or `gunzip`.
#
# What a repair changes: `bundle_gzip`, `bundle_bytes` and `bundle_sha256` -- the
# container around the tar archive. What it never changes: the tar bytes, every
# file inside, the per-file `content_sha256`, `manifest_sha256`,
# `content_digest` and `release_id`. The served bundle must always hash to the
# `bundle_sha256` the API reports, so the bytes are rewritten in the table
# together with their checksum rather than converted while serving.
#
# Operator-only: sourced by `scripts/repair-analysis-release-bundles.R`, not by
# the API or the worker. Needs `analysis-snapshot-release-manifest.R`.

#' Is this a zlib (RFC 1950) deflate stream?
#' @noRd
.analysis_release_is_zlib <- function(bytes) {
  if (!is.raw(bytes) || length(bytes) < 2L) {
    return(FALSE)
  }
  header <- as.integer(bytes[1:2])
  bitwAnd(header[[1]], 0x0fL) == 8L && (header[[1]] * 256L + header[[2]]) %% 31L == 0L
}

#' Hash every file of an uncompressed tar archive.
#' @return named character vector, archive path -> sha256.
#' @noRd
.analysis_release_tar_file_hashes <- function(tar_bytes) {
  work_dir <- tempfile("analysis-release-repair-")
  extract_dir <- file.path(work_dir, "files")
  dir.create(extract_dir, recursive = TRUE)
  on.exit(unlink(work_dir, recursive = TRUE, force = TRUE), add = TRUE)
  tar_path <- file.path(work_dir, "bundle.tar")
  writeBin(tar_bytes, tar_path)

  for (path in utils::untar(tar_path, list = TRUE, tar = "internal")) {
    .analysis_release_assert_safe_path(sub("/+$", "", path))
  }
  utils::untar(tar_path, exdir = extract_dir, tar = "internal")
  paths <- list.files(extract_dir, recursive = TRUE, all.files = TRUE)
  vapply(
    stats::setNames(paths, paths),
    function(path) digest::digest(file = file.path(extract_dir, path), algo = "sha256"),
    character(1)
  )
}

#' Convert one stored archive to gzip, or explain why it must be left alone.
#'
#' @param bytes stored `bundle_gzip`.
#' @param bundle_sha256 stored checksum of those bytes.
#' @param file_hashes named character vector, `file_path` -> `content_sha256`
#'   from `analysis_snapshot_release_file`.
#' @return list(status = "gzip" | "repairable" | "refused", reason, bytes, sha256).
analysis_release_convert_bundle <- function(bytes, bundle_sha256, file_hashes) {
  refuse <- function(reason) list(status = "refused", reason = reason, bytes = NULL, sha256 = NULL)

  if (!identical(analysis_release_sha256(bytes), tolower(bundle_sha256))) {
    return(refuse("stored bytes do not match bundle_sha256"))
  }
  if (analysis_release_is_gzip(bytes)) {
    return(list(status = "gzip", reason = NULL, bytes = bytes, sha256 = bundle_sha256))
  }
  if (!.analysis_release_is_zlib(bytes)) {
    return(refuse("stored bytes are neither gzip nor zlib"))
  }

  tar_bytes <- tryCatch(memDecompress(bytes, type = "gzip"), error = function(e) NULL)
  if (is.null(tar_bytes)) {
    return(refuse("stored zlib stream cannot be decompressed"))
  }
  archived <- tryCatch(.analysis_release_tar_file_hashes(tar_bytes), error = function(e) NULL)
  expected <- file_hashes[order(names(file_hashes))]
  if (is.null(archived) || !identical(archived[order(names(archived))], expected)) {
    return(refuse("archived files do not match analysis_snapshot_release_file"))
  }

  repaired <- analysis_release_gzip_bytes(tar_bytes)
  list(
    status = "repairable", reason = NULL, bytes = repaired,
    sha256 = analysis_release_sha256(repaired)
  )
}

#' Find, and optionally repair, every release whose archive is not gzip.
#'
#' Idempotent: a repaired release is reported as `gzip` on the next run.
#'
#' @param conn DBI connection.
#' @param apply write the repaired archives; the default only reports.
#' @return data.frame(release_id, status, status_after, old_sha256, new_sha256,
#'   reason), one row per release.
analysis_release_repair_bundles <- function(conn, apply = FALSE) {
  releases <- DBI::dbGetQuery(
    conn, "SELECT release_id FROM analysis_snapshot_release ORDER BY release_id"
  )$release_id

  # One archive in memory at a time; bundles can be tens of megabytes.
  rows <- lapply(as.character(releases), function(release_id) {
    head <- DBI::dbGetQuery(
      conn,
      "SELECT bundle_gzip, bundle_sha256 FROM analysis_snapshot_release WHERE release_id = ?",
      params = list(release_id)
    )
    files <- DBI::dbGetQuery(
      conn,
      "SELECT file_path, content_sha256 FROM analysis_snapshot_release_file WHERE release_id = ?",
      params = list(release_id)
    )
    old_sha256 <- as.character(head$bundle_sha256[[1]])
    result <- analysis_release_convert_bundle(
      head$bundle_gzip[[1]], old_sha256,
      stats::setNames(as.character(files$content_sha256), as.character(files$file_path))
    )

    status_after <- result$status
    if (isTRUE(apply) && identical(result$status, "repairable")) {
      # The checksum in the WHERE clause makes a concurrent repair a no-op. All
      # three columns change in one statement, so a reader never sees new bytes
      # with the old checksum.
      changed <- DBI::dbExecute(
        conn,
        "UPDATE analysis_snapshot_release
            SET bundle_gzip = ?, bundle_bytes = ?, bundle_sha256 = ?
          WHERE release_id = ? AND bundle_sha256 = ?",
        params = list(
          list(result$bytes), length(result$bytes), result$sha256, release_id, old_sha256
        )
      )
      status_after <- if (changed == 1L) "repaired" else "changed concurrently"
    }
    data.frame(
      release_id = release_id,
      status = result$status,
      status_after = status_after,
      old_sha256 = old_sha256,
      new_sha256 = if (is.null(result$sha256)) NA_character_ else result$sha256,
      reason = if (is.null(result$reason)) NA_character_ else result$reason,
      stringsAsFactors = FALSE
    )
  })
  if (length(rows) == 0L) {
    return(data.frame(
      release_id = character(), status = character(), status_after = character(),
      old_sha256 = character(), new_sha256 = character(), reason = character(),
      stringsAsFactors = FALSE
    ))
  }
  do.call(rbind, rows)
}
