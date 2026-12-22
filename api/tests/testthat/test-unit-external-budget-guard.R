# tests/testthat/test-unit-external-budget-guard.R
#
# Static guard (#344): every external HTTP fetcher must derive its timeout and
# retry window from external_proxy_budget(), never hardcode a numeric literal.
# A bypass re-introduced the head-of-line-blocking bug once already (GeneReviews,
# PR #389) after the original isolation work (PR #386) had fixed it.
#
# Pure test (no DB / no network) — runs on host:
#   cd api && Rscript --no-init-file -e \
#     "testthat::test_file('tests/testthat/test-unit-external-budget-guard.R')"

external_fetcher_files <- function() {
  fdir <- file.path(get_api_dir(), "functions")
  files <- list.files(fdir, pattern = "^external-proxy-.*\\.R$", full.names = TRUE)
  files <- c(files,
    file.path(fdir, "genereviews-lookup.R"),
    file.path(fdir, "disease-ontology-mapping-refresh.R"),
    file.path(fdir, "mondo-functions.R"),
    file.path(fdir, "publication-functions.R"),
    file.path(fdir, "comparisons-functions.R"),
    file.path(fdir, "hgnc-functions.R"),
    file.path(fdir, "hgnc-enrichment-gnomad.R"),
    file.path(fdir, "hpo-functions.R"),
    file.path(fdir, "import-guards.R"),
    file.path(fdir, "nddscore-release-source.R"),
    file.path(fdir, "omim-download-functions.R"),
    file.path(fdir, "pubtator-client.R")
  )
  missing <- files[!file.exists(files)]
  if (length(missing)) stop("Update this list, file moved: ", paste(basename(missing), collapse = ", "))
  # external-proxy-functions.R legitimately DEFINES the numeric budget defaults.
  files[!grepl("external-proxy-functions\\.R$", files)]
}

test_that("no external fetcher hardcodes req_timeout(<number>)", {
  offenders <- character()
  for (f in external_fetcher_files()) {
    src <- readLines(f, warn = FALSE)
    hits <- grep("(req_timeout\\(|timeout_seconds\\s*=)\\s*[0-9]", src, value = TRUE)
    if (length(hits)) offenders <- c(offenders, paste0(basename(f), ": ", trimws(hits)))
  }
  expect_identical(
    offenders, character(),
    info = paste(
      "Hardcoded req_timeout literals (use external_proxy_budget()):",
      paste(offenders, collapse = " | ")
    )
  )
})

test_that("no external fetcher hardcodes max_seconds=<number>", {
  offenders <- character()
  for (f in external_fetcher_files()) {
    src <- readLines(f, warn = FALSE)
    hits <- grep("max_seconds\\s*=\\s*[0-9]", src, value = TRUE)
    if (length(hits)) offenders <- c(offenders, paste0(basename(f), ": ", trimws(hits)))
  }
  expect_identical(
    offenders, character(),
    info = paste(
      "Hardcoded max_seconds literals (use external_proxy_budget()):",
      paste(offenders, collapse = " | ")
    )
  )
})

test_that("download.file() is only used where its timeout comes from the budget", {
  files <- list.files(file.path(get_api_dir(), "functions"), pattern = "\\.R$", full.names = TRUE)
  uses <- vapply(files, function(f) any(grepl("^[^#]*download\\.file\\(", readLines(f, warn = FALSE))), logical(1))
  # download_source_data() sets options(timeout) from external_proxy_budget().
  expect_identical(basename(files[uses]), "comparisons-functions.R")
})
