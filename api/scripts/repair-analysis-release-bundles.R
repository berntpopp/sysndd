#!/usr/bin/env Rscript
# Operator entrypoint: rewrite stored analysis-release archives that are zlib
# streams into real gzip, so `<release_id>.tar.gz` opens with `tar xzf`.
#
# Dry run by default; pass --apply to write. Safe to run twice. Only the archive
# container and its checksum change -- release ids, manifests, content digests
# and per-file checksums stay as published. See
# documentation/09-deployment.qmd, "Repairing release archives".
#
#   docker exec sysndd-api-1 Rscript /app/scripts/repair-analysis-release-bundles.R
#   docker exec sysndd-api-1 Rscript /app/scripts/repair-analysis-release-bundles.R --apply

args <- commandArgs(trailingOnly = TRUE)
unknown <- setdiff(args, "--apply")
if (length(unknown) > 0L) {
  stop("Unknown argument: ", paste(unknown, collapse = " "), " (only --apply is supported)")
}
apply_changes <- "--apply" %in% args

setwd("/app")
source("bootstrap/init_libraries.R", local = FALSE)
bootstrap_init_libraries()
source("bootstrap/load_modules.R", local = FALSE)
bootstrap_load_modules()
source("functions/analysis-snapshot-release-bundle-repair.R", local = FALSE)
source("bootstrap/create_pool.R", local = FALSE)

# Resolve the config section exactly like start_sysndd_api.R: Compose passes
# ENVIRONMENT (production/development/...), NOT API_CONFIG.
env_mode <- Sys.getenv("ENVIRONMENT", "local")
api_config <- if (tolower(env_mode) == "production") {
  "sysndd_db"
} else if (tolower(env_mode) == "development") {
  "sysndd_db_dev"
} else {
  "sysndd_db_local"
}
pool <- bootstrap_create_pool(config::get(api_config))

report <- analysis_release_repair_bundles(pool, apply = apply_changes)
pool::poolClose(pool)

for (i in seq_len(nrow(report))) {
  row <- report[i, ]
  cat(sprintf("%s: %s", row$release_id, row$status_after))
  if (!is.na(row$reason)) cat(sprintf(" (%s)", row$reason))
  if (identical(row$status, "repairable")) {
    cat(sprintf("\n  bundle_sha256 %s -> %s", row$old_sha256, row$new_sha256))
  }
  cat("\n")
}
cat(sprintf(
  "%d release(s): %d already gzip, %d need repair, %d refused.%s\n",
  nrow(report), sum(report$status == "gzip"), sum(report$status == "repairable"),
  sum(report$status == "refused"),
  if (!apply_changes && any(report$status == "repairable")) " Dry run; pass --apply to write." else ""
))
if (any(report$status == "refused")) quit(status = 1L)
