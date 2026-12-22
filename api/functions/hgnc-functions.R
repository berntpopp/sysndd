# functions/hgnc-functions.R
#### Download and enrichment of the HGNC gene set (stored by hgnc-store.R)

#' Update and Process HGNC Data
#'
#' This function checks for the latest HGNC file and downloads it if necessary,
#' then processes the gene information, updates STRINGdb identifiers, computes gene
#' coordinates, and returns a tibble with the updated data. If the data is updated
#' successfully, it saves it as a CSV file.
#'
#' @param hgnc_link The URL to download the latest HGNC file.
#' @param output_path String, the path where the output CSV file will be stored.
#' @param max_file_age Integer, the number of days to consider the file recent enough not to require re-downloading.
#' @return A tibble containing the updated non_alt_loci_set data.
#'
#' @examples
#' \dontrun{
#'   updated_hgnc_data <- update_process_hgnc_data()
#' }
#'
#' @export
# nolint start: line_length_linter
update_process_hgnc_data <- function(hgnc_link = "https://storage.googleapis.com/public-download-files/hgnc/tsv/tsv/non_alt_loci_set.txt",
# nolint end
                                     output_path = "data/",
                                     max_file_age = 1,
                                     progress_fn = NULL) {
  # Helper to safely call progress_fn (non-fatal on error)
  report <- function(step, message, current = NULL, total = NULL) {
    if (!is.null(progress_fn)) {
      tryCatch(progress_fn(step, message, current, total), error = function(e) NULL)
    }
  }
  # Get current date in YYYY-MM-DD format
  current_date <- format(Sys.Date(), "%Y-%m-%d")

  # define the file base name
  hgnc_file_basename <- "non_alt_loci_set"

  ## Step 1/9: Download HGNC data
  report("download", "Downloading HGNC data...", current = 1, total = 9)

  if (check_file_age(hgnc_file_basename, output_path, max_file_age)) {
    hgnc_file <- get_newest_file(hgnc_file_basename, output_path)
  } else {
    hgnc_file <- paste0(
      output_path,
      hgnc_file_basename,
      ".",
      current_date,
      ".txt"
    )

    import_download_file(
      hgnc_link, hgnc_file,
      label = "HGNC gene set", provider = "hgnc",
      validate_fn = function(path) {
        import_validate_table_file(path, "hgnc", min_columns = 40L, pattern = "^hgnc_id\tsymbol\t")
      }
    )
  }

  # All columns are text. Guessed types turn sparse columns, which are empty in
  # the first rows, into logical and lose their values.
  non_alt_loci_set <- read_delim(
    hgnc_file, "\t",
    col_types = readr::cols(.default = readr::col_character()), show_col_types = FALSE
  ) %>%
    mutate(update_date = current_date)

  ## Step 2/9: STRINGdb mapping
  report("stringdb", "STRINGdb mapping...", current = 2, total = 9)

  # get symbols for string db mapping
  non_alt_loci_set_table <- non_alt_loci_set %>%
    dplyr::select(symbol) %>%
    unique()

  # convert to data frame
  non_alt_loci_set_df <- non_alt_loci_set_table %>%
    as.data.frame()

  # Load STRINGdb database
  string_db <- STRINGdb$new(version = "11.5", species = 9606, score_threshold = 200, input_directory = output_path)

  # Map the gene symbols to STRING identifiers
  non_alt_loci_set_mapped <- string_db$map(non_alt_loci_set_df, "symbol")

  # Convert the mapped data to a tibble
  non_alt_loci_set_mapped_tibble <- as_tibble(non_alt_loci_set_mapped) %>%
    dplyr::filter(!is.na(STRING_id)) %>%
    group_by(symbol) %>%
    summarise(STRING_id = str_c(STRING_id, collapse = ";")) %>%
    ungroup() %>%
    unique()

  ## join with String identifiers
  non_alt_loci_set_string <- non_alt_loci_set %>%
    left_join(non_alt_loci_set_mapped_tibble, by = "symbol")

  # Compute gene coordinates from symbol and Ensembl ID
  # (broken into individual steps for progress reporting)

  ## Step 3/9: hg19 coordinates via Ensembl ID
  report("hg19_ensembl", "Ensembl coordinates: hg19 via Ensembl ID", current = 3, total = 9)
  non_alt_loci_set_coordinates <- non_alt_loci_set_string %>%
    mutate(
      hg19_coordinates_from_ensembl =
        gene_coordinates_from_ensembl(ensembl_gene_id)
    )

  ## Step 4/9: hg19 coordinates via symbol
  report("hg19_symbol", "Ensembl coordinates: hg19 via symbol", current = 4, total = 9)
  non_alt_loci_set_coordinates <- non_alt_loci_set_coordinates %>%
    mutate(
      hg19_coordinates_from_symbol =
        gene_coordinates_from_symbol(symbol)
    )

  ## Step 5/9: hg38 coordinates via Ensembl ID
  report("hg38_ensembl", "Ensembl coordinates: hg38 via Ensembl ID", current = 5, total = 9)
  non_alt_loci_set_coordinates <- non_alt_loci_set_coordinates %>%
    mutate(
      hg38_coordinates_from_ensembl =
        gene_coordinates_from_ensembl(ensembl_gene_id, reference = "hg38")
    )

  ## Step 6/9: hg38 coordinates via symbol
  report("hg38_symbol", "Ensembl coordinates: hg38 via symbol", current = 6, total = 9)
  non_alt_loci_set_coordinates <- non_alt_loci_set_coordinates %>%
    mutate(
      hg38_coordinates_from_symbol =
        gene_coordinates_from_symbol(symbol, reference = "hg38")
    ) %>%
    mutate(
      bed_hg19 =
        case_when(
          !is.na(hg19_coordinates_from_ensembl$bed_format) ~
            hg19_coordinates_from_ensembl$bed_format,
          is.na(hg19_coordinates_from_ensembl$bed_format) ~
            hg19_coordinates_from_symbol$bed_format,
        )
    ) %>%
    mutate(
      bed_hg38 =
        case_when(
          !is.na(hg38_coordinates_from_ensembl$bed_format) ~
            hg38_coordinates_from_ensembl$bed_format,
          is.na(hg38_coordinates_from_ensembl$bed_format) ~
            hg38_coordinates_from_symbol$bed_format,
        )
    ) %>%
    dplyr::select(
      -hg19_coordinates_from_ensembl,
      -hg19_coordinates_from_symbol,
      -hg38_coordinates_from_ensembl,
      -hg38_coordinates_from_symbol
    )

  ## Step 7/9: gnomAD constraint enrichment (per-gene progress handled inside)
  report("gnomad", "gnomAD constraint enrichment...", current = 7, total = 9)
  message("[HGNC update] Starting gnomAD constraint enrichment...")
  non_alt_loci_set_enriched <- enrich_gnomad_constraints(
    non_alt_loci_set_coordinates,
    progress_fn = progress_fn
  )

  ## Step 8/9: AlphaFold ID enrichment
  report("alphafold", "AlphaFold ID derivation", current = 8, total = 9)
  message("[HGNC update] Starting AlphaFold ID enrichment...")
  non_alt_loci_set_enriched <- enrich_alphafold_ids(non_alt_loci_set_enriched)

  # Return the tibble (DB write is reported by the executor)
  return(non_alt_loci_set_enriched)
}
