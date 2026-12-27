# When a worker is killed, its job runs again only if it was submitted with more
# than one attempt. Operators read which jobs these are in the deployment guide,
# so the guide and the submissions must name the same ones.

library(testthat)

RETRIED_JOB_TYPES <- c(
  analysis_snapshot_refresh = 3L,
  disease_ontology_mapping_refresh = 3L,
  publication_date_backfill = 2L
)

# Every call in `path` that passes both a literal job_type and max_attempts.
submissions_with_attempts <- function(path) {
  found <- integer()
  constants <- new.env(parent = baseenv())
  walk <- function(expr) {
    if (!is.call(expr)) {
      return(invisible(NULL))
    }
    args <- as.list(expr)
    if (all(c("job_type", "max_attempts") %in% names(args)) && is.character(args$job_type)) {
      found[[args$job_type]] <<- as.integer(eval(args$max_attempts, constants))
    }
    for (arg in args) {
      if (!missing(arg)) walk(arg)
    }
  }
  exprs <- parse(path, keep.source = FALSE)
  for (expr in exprs) {
    if (is.call(expr) && identical(expr[[1]], as.name("<-")) && is.name(expr[[2]]) &&
      grepl("_MAX_ATTEMPTS$", as.character(expr[[2]]))) {
      eval(expr, constants)
    }
  }
  for (expr in exprs) walk(expr)
  found
}

test_that("only the documented job types are submitted with more than one attempt", {
  files <- list.files(
    file.path(get_api_dir(), c("endpoints", "functions", "services", "scripts", "bootstrap", "core")),
    pattern = "[.]R$", full.names = TRUE
  )
  attempts <- unlist(lapply(files, submissions_with_attempts))
  attempts <- attempts[attempts > 1L]
  expect_identical(attempts[order(names(attempts))], RETRIED_JOB_TYPES)
})

test_that("the operator and agent guides name every job type that runs again", {
  guides <- file.path(get_api_dir(), "..", c(
    "documentation/09-deployment.qmd",
    ".agents/skills/sysndd-async-jobs/references/background-jobs.md"
  ))
  skip_if_not(all(file.exists(guides)), "the documentation is not mounted")
  for (guide in guides) {
    lines <- readLines(guide, warn = FALSE)
    paragraph <- lines[grepl("LEASE_EXPIRED", lines, fixed = TRUE)]
    expect_length(paragraph, 1L)
    for (job_type in names(RETRIED_JOB_TYPES)) {
      expect_match(
        paragraph, sprintf("`%s` \\([^)]*%d", job_type, RETRIED_JOB_TYPES[[job_type]]),
        info = paste(basename(guide), job_type)
      )
    }
  }
})
