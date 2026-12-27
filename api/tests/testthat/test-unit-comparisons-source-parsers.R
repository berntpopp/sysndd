# test-unit-comparisons-source-parsers.R
#
# Comparison source parsers against small files in the real upstream layout.

library(testthat)

for (file in c("external-proxy-functions", "import-guards", "omim-functions", "comparisons-parsers",
               "comparisons-omim")) {
  source_api_file(paste0("functions/", file, ".R"), local = FALSE)
}

write_lines <- function(lines, ext, .env = parent.frame()) {
  path <- withr::local_tempfile(fileext = ext, .local_envir = .env)
  writeLines(lines, path)
  path
}

test_that("PanelApp phenotypes yield the disease ids they name", {
  cases <- list(
    list("Triple-A syndrome, MONDO:0009279", "MONDO:0009279", "Triple-A syndrome"),
    list("KBG syndrome, OMIM:148050", "OMIM:148050", "KBG syndrome"),
    list("KBG syndrome 148050", "OMIM:148050", "KBG syndrome"),
    list("Intellectual disability (PMID: 25533962)", NA, "Intellectual disability"),
    list("Epilepsy, 29, MONDO:0014593", "MONDO:0014593", "Epilepsy, 29"),
    list("MONDO:0100038", "MONDO:0100038", NA)
  )
  for (case in cases) {
    result <- parse_panelapp_phenotypes(case[[1]])
    expect_equal(result$disease_ontology_id, as.character(case[[2]]), info = case[[1]])
    expect_equal(result$disease_ontology_name, as.character(case[[3]]), info = case[[1]])
  }
})

test_that("PanelApp entries with several ids give one row per id", {
  two <- parse_panelapp_phenotypes("Complex NDD, MONDO:0700092, OMIM:612621")
  expect_equal(two$disease_ontology_id, c("MONDO:0700092", "OMIM:612621"))
  expect_equal(two$disease_ontology_name, c("Complex NDD", "Complex NDD"))
  expect_equal(nrow(parse_panelapp_phenotypes(NA)), 1)
  expect_true(is.na(parse_panelapp_phenotypes("")$disease_ontology_id))
})

test_that("a MONDO id never becomes an OMIM id", {
  header <- c("Entity Name", "Entity type", "Gene Symbol", "Model_Of_Inheritance", "Phenotypes", "HPO",
              "Publications", "GEL_Status", "version", "Mode of pathogenicity")
  path <- write_lines(c(
    paste(header, collapse = "\t"),
    paste(c("A", "gene", "A1", "BIALLELIC", "First, MONDO:0100038;Second, OMIM:612621", "", "1;2", "3", "1.1", ""),
          collapse = "\t"),
    paste(c("R", "region", "", "", "", "", "", "3", "1.1", ""), collapse = "\t")
  ), ".tsv")
  result <- standardize_comparison_data(parse_panelapp_tsv(path), "panelapp", "2026-01-01")
  expect_equal(result$symbol, c("A1", "A1"))
  expect_equal(result$disease_ontology_id, c("MONDO:0100038", "OMIM:612621"))
  expect_equal(result$publication_id, c("1,2", "1,2"))
})

test_that("the SFARI syndromic flag is not read as a disease", {
  path <- write_lines(c(
    "status,gene-symbol,gene-name,ensembl-id,chromosome,genetic-category,gene-score,syndromic,eagle,number-of-reports",
    '9,ABAT,"4-aminobutyrate",ENSG00000183044,16,"Rare",2,1,,9'
  ), ".csv")
  result <- standardize_comparison_data(parse_sfari_csv(path), "sfari", "2026-01-01")
  expect_equal(result$symbol, "ABAT")
  expect_equal(result$category, "2")
  expect_true(is.na(result$disease_ontology_id))
  expect_true(is.na(result$disease_ontology_name))
})

test_that("NDD GeneHub tiers are read as text and an unusable table fails", {
  # 1,000+ rows of digits before the first "AR" made a guessed column numeric.
  lof <- write_lines(c("Gene,Tier", paste0("G", 1:1100, ",1"), "RECGENE,AR"), ".csv")
  missense <- write_lines(c("Gene,Total", "G1,5", "MISGENE,5"), ".csv")
  tiers <- ndd_genehub_category_lookup(lof, missense)
  category <- function(gene) tiers$category[tiers$gene_symbol == gene]
  expect_equal(category("RECGENE"), "AR")
  expect_equal(category("G1"), "Tier 1")
  expect_equal(category("MISGENE"), "Missense")

  expect_error(ndd_genehub_category_lookup(write_lines("<html>moved</html>", ".csv"), missense), "tier table")
  expect_error(ndd_genehub_category_lookup(lof, write_lines("Gene,Total", ".csv")), "tier table")
})

test_that("a '#' inside a genemap2 or mim2gene field does not cut the line", {
  row <- c("chr1", "1", "100", "1p36", "", "612345", "ABC1, GTF#2", "Gene #2 of the family", "ABC1", "123",
           "ENSG00000000001", "linkage #1", "Some disorder, 612346 (3), Autosomal dominant", "")
  path <- write_lines(c("# Copyright", "# Chromosome\tGenomic", paste(row, collapse = "\t")), ".txt")
  parsed <- parse_genemap2(path)
  expect_equal(parsed$disease_ontology_id, "OMIM:612346")
  expect_equal(parsed$Approved_Symbol, "ABC1")
})

test_that("OMIM-NDD reads phenotype_to_genes with and without a header", {
  data <- c("HP:0001249\tID\t1\tA#1\tOMIM:612346", "HP:0009999\tx\t2\tB1\tOMIM:612347")
  genemap2 <- tibble::tibble(
    disease_ontology_id = c("OMIM:612346", "OMIM:612347"), Approved_Symbol = c("A1", "B1"),
    disease_ontology_name = c("a", "b"), hpo_mode_of_inheritance_term_name = NA_character_
  )
  for (header in list("hpo_id\thpo_name\tncbi_gene_id\tgene_symbol\tdisease_id", "#Format: x\ty", character())) {
    result <- adapt_genemap2_for_comparisons(
      genemap2, write_lines(c(header, data), ".txt"), ndd_terms = "HP:0001249"
    )
    expect_equal(result$gene_symbol, "A1")
  }
  standardized <- standardize_comparison_data(result, "omim_ndd", "2026-01-01")
  expect_match(standardized$granularity, "disease")
})
