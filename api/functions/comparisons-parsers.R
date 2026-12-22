# api/functions/comparisons-parsers.R
#
# Per-source parsers + schema normalization for the comparisons data refresh.
# Extracted from comparisons-functions.R (WP #346 / #502) to keep both files
# under the 600-line soft ceiling; behavior is unchanged. These functions are
# pure transforms over downloaded files and depend only on the tidyverse
# (dplyr/readr/tidyr/stringr) plus jsonlite/pdftools loaded by the API/worker.
#
# Sourced by api/bootstrap/setup_workers.R (worker) before comparisons-functions.R.
#
# Functions:
#   - parse_radboudumc_pdf / parse_gene2phenotype_csv / parse_panelapp_tsv /
#     parse_sfari_csv / parse_ndd_genehub_csv / parse_orphanet_json
#   - adapt_genemap2_for_comparisons(genemap2_data, phenotype_to_genes_path)
#   - standardize_comparison_data(parsed_data, source_name, import_date)

#' Read a source table with every column as text
#'
#' Guessed types damage identifiers: a PMID of 30000000 turns into "3e+07", a
#' panel version of 8.10 into 8.1, and a mostly empty column into logical NA.
read_comparison_table <- function(file_path, delim = ",") {
  read_delim(
    file_path, delim = delim, trim_ws = TRUE,
    col_types = cols(.default = col_character()), show_col_types = FALSE
  )
}

#' Parse Radboudumc PDF
#'
#' Parses the Radboudumc ID gene panel PDF to extract gene symbols and OMIM IDs.
#' Adapted from the original script's radboudumc parsing logic.
#'
#' @param file_path Path to downloaded PDF file
#'
#' @return Tibble with columns: gene_symbol, OMIMdiseaseID, list, version
#'
#' @export
parse_radboudumc_pdf <- function(file_path) {
  if (!requireNamespace("pdftools", quietly = TRUE)) {
    stop("pdftools package required for PDF parsing")
  }

  # Read PDF text
  pdf_pages <- pdftools::pdf_text(file_path)

  # Extract version from first page (first line typically contains version)
  version <- pdf_pages[1] %>%
    str_extract(pattern = "^.+\\n") %>%
    str_remove(pattern = "\\n") %>%
    str_squish()

  # Parse all pages
  radboudumc_pdf_list <- pdf_pages %>%
    read_lines(skip = 3) %>%
    str_squish() %>%
    as_tibble() %>%
    separate(value,
             c("gene_symbol", "MedianCoverage", "pCoveredo10x", "pCoveredo20x", "OMIMdiseaseID"),
             sep = " ",
             fill = "right",
             extra = "drop") %>%
    dplyr::filter(!is.na(gene_symbol)) %>%
    # Filter out PDF header/footer text and non-gene entries
    dplyr::filter(!(gene_symbol %in% c(
      "", "%", "OMIM", "Gene", "Genes", "Median", "Ad",
      "Coverage", "Covered", "Non", "EAS.GenProductCoverage.pdf.footer.ad01",
      "PHENOTYPE", "DESCRIPTION", "ALACRIMIA", "ADDISONIANISM-"
    ))) %>%
    # Valid gene symbols are uppercase, 1-12 chars, alphanumeric with optional dash/number
    # Filter out entries that look like descriptions (contain lowercase, end with dash, etc.)
    dplyr::filter(str_detect(gene_symbol, "^[A-Z0-9][A-Z0-9-]*[A-Z0-9]$|^[A-Z0-9]$")) %>%
    dplyr::filter(nchar(gene_symbol) <= 15)

  # Clean up OMIM IDs
  result <- radboudumc_pdf_list %>%
    dplyr::select(gene_symbol, OMIMdiseaseID) %>%
    mutate(
      OMIMdiseaseID = na_if(OMIMdiseaseID, "-"),
      list = "radboudumc_ID",
      version = version
    )

  return(result)
}

#' Parse Gene2Phenotype CSV
#'
#' Parses the Gene2Phenotype DDG2P CSV (gzipped) file.
#'
#' @param file_path Path to downloaded CSV.gz file
#'
#' @return Tibble with extracted columns
#'
#' @export
parse_gene2phenotype_csv <- function(file_path) {
  data <- read_comparison_table(file_path)

  # G2P changed their column names in 2026:
  #   "confidence category" -> "confidence"
  #   "mutation consequence" -> "variant consequence"
  #   "pmids" -> "publications"
  result <- data %>%
    dplyr::select(
      gene_symbol = `gene symbol`,
      disease_ontology_name = `disease name`,
      disease_ontology_id = `disease mim`,
      category = confidence,
      inheritance = `allelic requirement`,
      pathogenicity_mode = `variant consequence`,
      phenotype = phenotypes,
      publication_id = publications
    ) %>%
    mutate(
      list = "gene2phenotype",
      version = basename(file_path) %>% str_remove(pattern = "\\.csv(\\.gz)?$")
    )

  return(result)
}

#' Parse PanelApp TSV
#'
#' Parses the PanelApp intellectual disability panel TSV file.
#'
#' @param file_path Path to downloaded TSV file
#'
#' @return Tibble with extracted columns
#'
#' @export
parse_panelapp_tsv <- function(file_path) {
  data <- read_comparison_table(file_path, delim = "\t")

  # Filter for genes only (not regions/STRs)
  result <- data %>%
    dplyr::filter(`Entity type` == "gene") %>%
    dplyr::select(
      gene_symbol = `Gene Symbol`,
      disease_ontology = Phenotypes,
      category = GEL_Status,
      inheritance = Model_Of_Inheritance,
      pathogenicity_mode = `Mode of pathogenicity`,
      phenotype = HPO,
      publication_id = Publications,
      version
    ) %>%
    mutate(list = "panelapp")

  return(result)
}

#' Parse SFARI CSV
#'
#' Parses the SFARI autism gene database CSV file.
#'
#' @param file_path Path to downloaded CSV file
#'
#' @return Tibble with extracted columns
#'
#' @export
parse_sfari_csv <- function(file_path) {
  data <- read_comparison_table(file_path)

  result <- data %>%
    dplyr::select(
      gene_symbol = `gene-symbol`,
      category = `gene-score`
    ) %>%
    mutate(
      list = "sfari",
      version = basename(file_path) %>% str_remove(pattern = "\\.csv$")
    )

  return(result)
}

#' Parse Geisinger DBD / NDD GeneHub CSV
#'
#' Parses the Developmental Brain Disorders gene database.
#'
#' The original DBD database (`dbd.geisingeradmi.org`) was retired and migrated
#' to NDD GeneHub (`nddgenehub.org`), which publishes the canonical case-level
#' "Full-Data.csv" export. It is the direct successor to the legacy
#' `DBD-Genes-Full-Data.csv` that the original importer consumed: one row per
#' curated case, keyed by `Gene Symbol`, carrying a `PubMed ID`, the seven
#' phenotype-category flags (`ID`, `ASD`, `EP`, `ADHD`, `SCZ`, `BD`, `CP` marked
#' with "X" when present), and per-variant `Variant 1 Inheritance` /
#' `Variant 1 Chr`.
#'
#' This parser aggregates the case-level rows to one row per gene, mirroring the
#' original importer: the union of flagged phenotypes, the distinct set of PubMed
#' IDs, and the distinct set of derived inheritance modes (X-linked when the
#' variant is on the X chromosome, otherwise mapped from the case inheritance
#' vocabulary). Category is "Definitive" because every gene in this export is a
#' curated NDD gene (DBD tiers 1-4 / AR live only in the derived per-mechanism
#' `Full-*-Table-Data.csv` files, which do not cover all genes and carry no
#' publications).
#'
#' The parser is schema-tolerant: it only reads columns that are present, so an
#' upstream column addition/removal does not break the refresh.
#'
#' @param file_path Path to downloaded CSV file
#'
#' @return Tibble with columns: gene_symbol, category, inheritance, phenotype,
#'   publication_id, list, version
#'
#' @export
# NDD GeneHub publishes the evidence tier in the per-mechanism table exports, not
# in the case-level Full-Data.csv: Full-LoF-Table-Data.csv carries the LoF `Tier`
# (1-4, or AR), and Full-Missense-Table-Data.csv lists the Missense-classified
# genes. A gene present in Full-Data.csv but in neither table has a single
# reported LoF variant and is "Unclassified". See https://nddgenehub.org/methodology.
NDD_GENEHUB_LOF_URL <- "https://nddgenehub.org/files/Full-LoF-Table-Data.csv"
NDD_GENEHUB_MISSENSE_URL <- "https://nddgenehub.org/files/Full-Missense-Table-Data.csv"

#' Build the NDD GeneHub gene -> evidence-tier category lookup.
#'
#' Reads the LoF + Missense tier tables (URLs by default, local paths for tests).
#' Best-effort: a table that cannot be read contributes nothing. LoF tier wins
#' over Missense when a gene is in both.
#'
#' @return Tibble(gene_symbol, category) with category in
#'   {AR, Tier 1, Tier 2, Tier 3, Tier 4, Missense}.
#' @export
ndd_genehub_category_lookup <- function(lof_path = NDD_GENEHUB_LOF_URL,
                                        missense_path = NDD_GENEHUB_MISSENSE_URL) {
  # "Unclassified" is what a gene missing from both tables gets, so an
  # unreadable table must fail the source instead of downgrading its genes.
  read_tier_table <- function(path, required) {
    data <- read_comparison_table(path)
    if (nrow(data) == 0 || !all(required %in% colnames(data))) {
      stop(sprintf("NDD GeneHub tier table is empty or lacks %s: %s",
                   paste(required, collapse = "/"), path), call. = FALSE)
    }
    data
  }
  tier_labels <- c("AR" = "AR", "1" = "Tier 1", "2" = "Tier 2", "3" = "Tier 3", "4" = "Tier 4")

  lof_cat <- read_tier_table(lof_path, c("Gene", "Tier")) %>%
    dplyr::transmute(gene_symbol = Gene, category = unname(tier_labels[Tier])) %>%
    dplyr::filter(!is.na(category) & !is.na(gene_symbol))

  missense_cat <- read_tier_table(missense_path, "Gene") %>%
    dplyr::transmute(gene_symbol = Gene, category = "Missense") %>%
    dplyr::filter(!is.na(gene_symbol)) %>%
    dplyr::anti_join(lof_cat, by = "gene_symbol")

  dplyr::bind_rows(lof_cat, missense_cat) %>% dplyr::distinct(gene_symbol, .keep_all = TRUE)
}

parse_ndd_genehub_csv <- function(file_path, category_lookup = NULL) {
  data <- read_comparison_table(file_path)

  gene_col <- intersect(c("Gene Symbol", "Gene"), colnames(data))[1]
  if (is.na(gene_col)) {
    stop("Geisinger/NDD GeneHub CSV missing expected 'Gene Symbol' column")
  }
  data <- data %>%
    rename(gene_symbol = !!gene_col) %>%
    mutate(gene_symbol = as.character(gene_symbol)) %>%
    dplyr::filter(!is.na(gene_symbol) & gene_symbol != "")

  # Phenotype-category flags -> human-readable labels (present only if flagged).
  pheno_labels <- c(
    ID   = "Intellectual disability",
    ASD  = "Autism",
    EP   = "Epilepsy",
    ADHD = "Attention deficit hyperactivity disorder",
    SCZ  = "Schizophrenia",
    BD   = "Bipolar disorder",
    CP   = "Cerebral palsy"
  )
  pheno_labels <- pheno_labels[names(pheno_labels) %in% colnames(data)]

  base <- data %>% dplyr::distinct(gene_symbol)

  # Phenotypes: a gene has phenotype P if any of its cases flags column P.
  if (length(pheno_labels) > 0) {
    pheno_agg <- data %>%
      dplyr::select(gene_symbol, dplyr::all_of(names(pheno_labels))) %>%
      mutate(across(dplyr::all_of(names(pheno_labels)), as.character)) %>%
      pivot_longer(-gene_symbol, names_to = "code", values_to = "flag") %>%
      dplyr::filter(!is.na(flag) & flag != "") %>%
      mutate(pheno = unname(pheno_labels[code])) %>%
      dplyr::distinct(gene_symbol, pheno) %>%
      group_by(gene_symbol) %>%
      summarise(phenotype = paste(sort(unique(pheno)), collapse = ";"), .groups = "drop")
    base <- base %>% left_join(pheno_agg, by = "gene_symbol")
  } else {
    base <- base %>% mutate(phenotype = NA_character_)
  }

  # Publications: distinct PubMed IDs per gene.
  if ("PubMed ID" %in% colnames(data)) {
    pub_agg <- data %>%
      dplyr::transmute(gene_symbol, pmid = str_extract_all(as.character(`PubMed ID`), "[0-9]+")) %>%
      tidyr::unnest(pmid) %>%
      dplyr::filter(!is.na(pmid) & pmid != "") %>%
      dplyr::distinct(gene_symbol, pmid) %>%
      group_by(gene_symbol) %>%
      summarise(publication_id = paste(unique(pmid), collapse = ";"), .groups = "drop")
    base <- base %>% left_join(pub_agg, by = "gene_symbol")
  } else {
    base <- base %>% mutate(publication_id = NA_character_)
  }

  # Inheritance: X-linked when on the X chromosome, else mapped from the case
  # inheritance vocabulary (mirrors the original DBD importer's lookup).
  if ("Variant 1 Inheritance" %in% colnames(data)) {
    chr_col <- if ("Variant 1 Chr" %in% colnames(data)) as.character(data[["Variant 1 Chr"]]) else NA_character_
    inh_agg <- data %>%
      mutate(
        .chr = chr_col,
        .inh_raw = as.character(`Variant 1 Inheritance`),
        inheritance_term = dplyr::case_when(
          .chr %in% c("X", "23") ~ "X-linked inheritance",
          .inh_raw == "De novo" ~ "Sporadic",
          .inh_raw %in% c("Inherited", "Maternal", "Paternal", "Parental", "Unknown") ~
            "Autosomal dominant inheritance",
          .inh_raw == "Bi-parental" ~ "Autosomal recessive inheritance",
          .inh_raw == "Mosaic" ~ "Somatic mosaicism",
          TRUE ~ NA_character_
        )
      ) %>%
      dplyr::filter(!is.na(inheritance_term)) %>%
      dplyr::distinct(gene_symbol, inheritance_term) %>%
      group_by(gene_symbol) %>%
      summarise(inheritance = paste(sort(unique(inheritance_term)), collapse = ";"), .groups = "drop")
    base <- base %>% left_join(inh_agg, by = "gene_symbol")
  } else {
    base <- base %>% mutate(inheritance = NA_character_)
  }

  # Category is the NDD GeneHub evidence tier (AR / Tier 1-4 / Missense), from the
  # tier tables; genes in neither table are "Unclassified".
  if (is.null(category_lookup)) {
    category_lookup <- ndd_genehub_category_lookup()
  }
  base <- base %>% left_join(category_lookup, by = "gene_symbol")

  result <- base %>%
    mutate(
      list = "ndd_genehub",
      category = dplyr::coalesce(category, "Unclassified"),
      version = basename(file_path) %>% str_remove(pattern = "\\.csv$")
    )

  return(result)
}

#' Parse Orphanet ID JSON
#'
#' Parses the Orphanet ID genes JSON from their API endpoint.
#'
#' @param file_path Path to downloaded JSON file
#'
#' @return Tibble with extracted columns
#'
#' @export
parse_orphanet_json <- function(file_path) {
  json_content <- paste(readLines(file_path, warn = FALSE), collapse = "")
  json_data <- fromJSON(json_content)

  result <- as_tibble(json_data$data) %>%
    dplyr::filter(GeneType != "Disorder-associated locus") %>%
    mutate(
      list = "orphanet_id",
      version = basename(file_path) %>% str_remove(pattern = "\\.json$"),
      category = "Definitive",
      SourceOfValidation = str_replace_all(SourceOfValidation, " ", ""),
      DisorderOMIM = str_replace_all(DisorderOMIM, "(?=[1-9][0-9]{5})", "OMIM:"),
      DisorderOMIM = str_replace_all(DisorderOMIM, ", ", ";"),
      OrphaCode = str_replace_all(OrphaCode, " ", ""),
      DisorderGeneAssociationType = str_replace_all(DisorderGeneAssociationType, "<br>", ""),
      SourceOfValidation = na_if(SourceOfValidation, "NULL")
    ) %>%
    separate_rows(Inheritance, sep = ", ") %>%
    dplyr::select(
      gene_symbol = GeneSymbol,
      disease_ontology_id = OrphaCode,
      disease_ontology_name = DisorderName,
      inheritance = Inheritance,
      pathogenicity_mode = DisorderGeneAssociationType,
      publication_id = SourceOfValidation,
      list,
      version,
      category
    )

  return(result)
}

# MONDO ids have seven digits. OMIM phenotype numbers have six, are often written
# without a prefix, and must not be cut out of a longer number.
PANELAPP_DISEASE_ID_PATTERN <- paste0(
  "MONDO:\\s*[0-9]{7}(?![0-9])",
  "|O?MIM[:#]?\\s*[1-6][0-9]{5}(?![0-9])",
  "|(?<![0-9A-Za-z:.])[1-6][0-9]{5}(?![0-9])"
)

#' Split a PanelApp `Phenotypes` value into disease names and ids
#'
#' PanelApp separates diseases with ";", and each free-text entry may name an
#' OMIM number, a MONDO id, both, several, or none. Text without an id keeps its
#' row with a missing id.
#'
#' @param value One `Phenotypes` value (may be NA).
#' @return Tibble `disease_ontology_name`, `disease_ontology_id`, at least one row.
parse_panelapp_phenotypes <- function(value) {
  clean_name <- function(x) {
    x <- str_replace_all(x, "\\(\\s*\\)|\\[\\s*\\]", " ")
    str_squish(str_replace_all(str_squish(x), "^[,;:/ ]+|[,;:/ ]+$", ""))
  }
  none <- tibble(disease_ontology_name = NA_character_, disease_ontology_id = NA_character_)

  entries <- str_split(coalesce(value, ""), ";")[[1]]
  rows <- lapply(entries, function(entry) {
    # Literature references are numbers too, but not diseases.
    entry <- str_replace_all(
      entry, regex("\\(?\\bPMIDs?\\b:?[\\s0-9,:]*\\)?", ignore_case = TRUE), " "
    )
    ids <- str_extract_all(entry, PANELAPP_DISEASE_ID_PATTERN)[[1]]
    texts <- vapply(str_split(entry, PANELAPP_DISEASE_ID_PATTERN)[[1]], clean_name, character(1))
    if (length(ids) == 0) {
      return(if (nzchar(texts[[1]])) {
        tibble(disease_ontology_name = texts[[1]], disease_ontology_id = NA_character_)
      })
    }

    # The name stands in front of its id. A directly following id, or one at the
    # start of the entry, shares the neighbouring name.
    trailing <- texts[[length(texts)]]
    disease_names <- texts[-length(texts)]
    disease_names[[length(ids)]] <- clean_name(paste(disease_names[[length(ids)]], trailing))
    for (i in seq_along(disease_names)[-1]) {
      if (!nzchar(disease_names[[i]])) disease_names[[i]] <- disease_names[[i - 1]]
    }
    is_mondo <- str_detect(ids, "^MONDO")
    tibble(
      disease_ontology_name = unname(na_if(disease_names, "")),
      disease_ontology_id = paste0(ifelse(is_mondo, "MONDO:", "OMIM:"), str_extract(ids, "[0-9]+$"))
    )
  })

  result <- dplyr::distinct(dplyr::bind_rows(rows))
  if (nrow(result) == 0) none else result
}

#' Standardize Comparison Data
#'
#' Normalizes parsed data from any source to the common schema used in
#' ndd_database_comparison table.
#'
#' @param parsed_data Tibble from a parse_* function
#' @param source_name Name of the source (e.g., "radboudumc_ID")
#' @param import_date Date string for import_date column
#'
#' @return Tibble with standardized columns
#'
#' @export
standardize_comparison_data <- function(parsed_data, source_name, import_date) {
  # Define expected columns
  expected_cols <- c(
    "symbol", "hgnc_id", "disease_ontology_id", "disease_ontology_name",
    "inheritance", "category", "pathogenicity_mode", "phenotype",
    "publication_id", "list", "version", "import_date", "granularity"
  )

  # Start with the parsed data
  result <- parsed_data

  # Rename gene_symbol to symbol if present
  if ("gene_symbol" %in% colnames(result)) {
    result <- result %>% rename(symbol = gene_symbol)
  }

  # Ensure all expected columns exist
  for (col in expected_cols) {
    if (!col %in% colnames(result)) {
      result[[col]] <- NA_character_
    }
  }

  # Set import_date
  result$import_date <- import_date

  # Set source-specific granularity
  result$granularity <- switch(source_name,
    "radboudumc_ID" = "gene,disease,category(implied)",
    "gene2phenotype" = "gene,disease,inheritance,category,pathogenicity",
    "panelapp" = "gene,disease(aggregated),inheritance(aggregated),category,pathogenicity(incomplete)",
    "sfari" = "gene,category",
    "ndd_genehub" = "gene,phenotype,inheritance(derived),publication,category(implied)",
    "omim_ndd" = "gene(aggregated),disease,inheritance(aggregated),category(implied)",
    "orphanet_id" = "gene,disease,inheritance,category(implied),pathogenicity(low-resolution)",
    "unknown"
  )

  # Handle radboudumc-specific OMIM ID formatting and set category
  # Original script sets category = "Definitive" for all radboudumc entries
  if (source_name == "radboudumc_ID" && "OMIMdiseaseID" %in% colnames(result)) {
    result <- result %>%
      dplyr::select(-any_of("disease_ontology_id")) %>%
      rename(disease_ontology_id = OMIMdiseaseID) %>%
      separate_rows(disease_ontology_id, sep = ";") %>%
      mutate(
        disease_ontology_id = case_when(
          is.na(disease_ontology_id) ~ disease_ontology_id,
          !is.na(disease_ontology_id) ~ paste0("OMIM:", disease_ontology_id)
        ),
        category = "Definitive"  # All radboudumc entries are considered Definitive
      )
  }

  # Geisinger / NDD GeneHub: the parser now carries the real DBD tier
  # (Tier 1-4 / AR) through as `category`; do not flatten it to "Definitive".

  # Handle gene2phenotype OMIM ID formatting
  if (source_name == "gene2phenotype") {
    result <- result %>%
      mutate(
        # Convert to character first (new G2P format has numeric disease_mim column)
        disease_ontology_id = as.character(disease_ontology_id),
        # Handle both old format ("No disease mim" text) and new format (NA)
        disease_ontology_id = na_if(disease_ontology_id, "No disease mim"),
        disease_ontology_id = case_when(
          is.na(disease_ontology_id) ~ NA_character_,
          TRUE ~ paste0("OMIM:", disease_ontology_id)
        ),
        phenotype = str_replace_all(phenotype, ";", ","),
        publication_id = str_replace_all(publication_id, ";", ",")
      )
  }

  # Handle panelapp OMIM/MONDO ID extraction
  if (source_name == "panelapp" && "disease_ontology" %in% colnames(result)) {
    result <- result %>%
      dplyr::select(-any_of(c("disease_ontology_id", "disease_ontology_name"))) %>%
      mutate(
        disease = lapply(disease_ontology, parse_panelapp_phenotypes),
        category = as.character(category),
        version = as.character(version),
        publication_id = str_replace_all(publication_id, ";", ",")
      ) %>%
      tidyr::unnest(disease)
  }

  # Select only expected columns in order
  result <- result %>%
    dplyr::select(all_of(expected_cols))

  return(result)
}
