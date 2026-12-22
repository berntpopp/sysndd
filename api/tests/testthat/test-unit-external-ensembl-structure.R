# test-unit-external-ensembl-structure.R
# fetch_ensembl_gene_structure(): shape of the canonical transcript. The upstream
# request is stubbed, so no network is needed.

source_api_file("functions/external-proxy-functions.R", local = FALSE)
source_api_file("functions/external-proxy-ensembl.R", local = FALSE)

# Reverse-strand gene with two transcripts; only `translation` differs per test.
stub_ensembl <- function(translation) {
  canonical <- list(
    id = "ENST2", is_canonical = 1, start = 100, end = 900, biotype = "protein_coding",
    Exon = list(list(id = "E1", start = 700, end = 900), list(id = "E2", start = 100, end = 300))
  )
  canonical$Translation <- translation
  lookup <- list(
    seq_region_name = "X", start = 100, end = 900, strand = -1,
    Transcript = list(
      list(id = "ENST1", is_canonical = 0, Translation = list(start = 1, end = 2)),
      canonical
    )
  )
  function(url, ...) {
    if (grepl("/xrefs/symbol/", url)) list(list(type = "gene", id = "ENSG1")) else lookup
  }
}

test_that("the coding region of the canonical transcript is reported", {
  mockery::stub(
    fetch_ensembl_gene_structure, "make_external_request",
    stub_ensembl(list(start = 250, end = 850))
  )
  result <- fetch_ensembl_gene_structure("MECP2")

  expect_equal(result$canonical_transcript$transcript_id, "ENST2")
  expect_equal(result$canonical_transcript$cds_start, 250)
  expect_equal(result$canonical_transcript$cds_end, 850)
  expect_length(result$canonical_transcript$exons, 2)
})

test_that("a non-coding transcript has no coding region, instead of an empty one", {
  mockery::stub(fetch_ensembl_gene_structure, "make_external_request", stub_ensembl(NULL))
  result <- fetch_ensembl_gene_structure("XIST")

  # A NULL entry would reach the client as `{}`, which looks like a value.
  expect_false(any(c("cds_start", "cds_end") %in% names(result$canonical_transcript)))
  json <- jsonlite::toJSON(result, auto_unbox = TRUE)
  expect_false(grepl("cds_", json))
})

test_that("a gene without a canonical transcript is not found, not an outage", {
  upstream <- stub_ensembl(NULL)
  mockery::stub(fetch_ensembl_gene_structure, "make_external_request", function(url, ...) {
    answer <- upstream(url)
    if (!is.null(answer$Transcript)) answer$Transcript <- answer$Transcript[1]
    answer
  })
  result <- fetch_ensembl_gene_structure("GENE1")
  expect_false(result$found)
  expect_null(result$error)

  # The route handler, run on that answer.
  definitions <- parse(file.path(get_api_dir(), "endpoints", "external_endpoints.R"))
  is_route <- vapply(definitions, function(definition) {
    any(grepl("/api/external/ensembl/structure/", deparse(definition), fixed = TRUE))
  }, logical(1))
  expect_equal(sum(is_route), 1L)
  handler_env <- new.env(parent = environment(fetch_ensembl_gene_structure))
  handler_env$fetch_ensembl_gene_structure_mem <- function(symbol) result
  handler <- eval(definitions[[which(is_route)]], handler_env)
  res <- new.env()
  problem <- handler("GENE1", res)
  expect_equal(res$status, 404L)
  expect_match(problem$detail, "canonical transcript")
})
