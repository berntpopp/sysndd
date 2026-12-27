# functions/ontology-functions.R

require(ontologyIndex) # Needed to read ontology files
require(tidyverse) # For data manipulation

# Source OMIM and MONDO functions for new data source workflow
# Uses conditional sourcing for portability (Plumber vs standalone execution)
omim_functions_path <- if (file.exists("functions/omim-functions.R")) {
  "functions/omim-functions.R"
} else if (file.exists("api/functions/omim-functions.R")) {
  "api/functions/omim-functions.R"
} else {
  file.path(find.package("api", quiet = TRUE)[1] %||% ".", "functions/omim-functions.R")
}
if (file.exists(omim_functions_path)) source(omim_functions_path)

mondo_functions_path <- if (file.exists("functions/mondo-functions.R")) {
  "functions/mondo-functions.R"
} else if (file.exists("api/functions/mondo-functions.R")) {
  "api/functions/mondo-functions.R"
} else {
  file.path(find.package("api", quiet = TRUE)[1] %||% ".", "functions/mondo-functions.R")
}
if (file.exists(mondo_functions_path)) source(mondo_functions_path)


#' Remappings that would violate the unique key of ndd_entity
#'
#' Two entities can differ only in the disease version. When both versions become
#' one, the second UPDATE would fail and take the whole refresh with it.
#'
#' @param fixes Tibble with old_version and new_version.
#' @param entities All entities: disease_ontology_id_version, hgnc_id,
#'   hpo_mode_of_inheritance_term, ndd_phenotype.
#' @return Character vector of old_version values that cannot be applied.
#' @keywords internal
ontology_colliding_fixes <- function(fixes, entities) {
  key_columns <- c("hgnc_id", "hpo_mode_of_inheritance_term", "ndd_phenotype")
  colliding <- character()
  if (!all(key_columns %in% names(entities))) {
    return(colliding)
  }
  # The key ignores rows with a NULL.
  entities <- entities[stats::complete.cases(entities[c(key_columns, "disease_ontology_id_version")]), ]
  current <- as.character(entities$disease_ontology_id_version)
  # An entity that stays where it is can be in the way of another one: repeat.
  repeat {
    moves <- current %in% fixes$old_version
    target <- ifelse(moves, fixes$new_version[match(current, fixes$old_version)], current)
    key <- do.call(paste, c(entities[key_columns], list(target, sep = "\r")))
    blocked <- unique(current[moves & (duplicated(key) | duplicated(key, fromLast = TRUE))])
    if (length(blocked) == 0) {
      return(colliding)
    }
    colliding <- c(colliding, blocked)
    fixes <- fixes[!fixes$old_version %in% blocked, ]
  }
}


#' Identify Critical Ontology Changes
#'
#' Compares the disease rows that entities reference with the updated ontology
#' set. A reference is affected when its version id is gone, when the id now
#' stands for another gene or inheritance, or when the disease was renamed. The
#' first two need a new version id: it is looked up by disease, gene and
#' inheritance, then by name, gene and inheritance, and used only when the answer
#' is unambiguous.
#'
#' @param disease_ontology_set_update Updated disease ontology dataset.
#' @param disease_ontology_set Current disease ontology dataset.
#' @param entity_ontology_set References of ALL entities, approved or not
#'   (column disease_ontology_id_version). With the columns hgnc_id,
#'   hpo_mode_of_inheritance_term and ndd_phenotype, remappings that would create
#'   a duplicate entity are found as well.
#' @param blocking_versions Version ids whose loss needs a curator, i.e. those of
#'   publicly visible entities. NULL means every referenced version.
#' @return A list with:
#'   \describe{
#'     \item{auto_fixes}{Tibble of remappings with columns old_version,
#'       new_version, fix_type ("id_fingerprint" or "name_fingerprint").}
#'     \item{critical}{Current rows that block the update, with a column reason:
#'       "no_successor", or "duplicate_entity" when moving the entity to the
#'       successor would make it equal to another entity.}
#'     \item{accepted}{Like critical, but the row is inactive already: an earlier
#'       Force Apply kept it. Still open for a curator, no reason to block again.}
#'     \item{retained}{Current rows without a successor that only hidden entities
#'       use; `refresh_disease_ontology_set()` keeps them as inactive rows.}
#'     \item{summary}{List with total_affected, auto_fixable, truly_critical, accepted
#'       and retained counts.}
#'   }
#' @export
identify_critical_ontology_changes <- function(disease_ontology_set_update,
                                               disease_ontology_set,
                                               entity_ontology_set,
                                               blocking_versions = NULL) {
  update <- disease_ontology_set_update
  used <- disease_ontology_set %>%
    dplyr::filter(
      disease_ontology_id_version %in% entity_ontology_set$disease_ontology_id_version
    )

  position <- match(used$disease_ontology_id_version, update$disease_ontology_id_version)
  gone <- is.na(position)
  repurposed <- !gone & !ontology_same_meaning(
    used$hgnc_id, used$hpo_mode_of_inheritance_term,
    update$hgnc_id[position], update$hpo_mode_of_inheritance_term[position]
  )
  renamed <- !gone & !(used$disease_ontology_name %in% update$disease_ontology_name)

  fingerprint <- function(rows, column) {
    paste(rows[[column]], rows$hgnc_id, rows$hpo_mode_of_inheritance_term, sep = "\r")
  }
  lost <- used[gone | repurposed, , drop = FALSE]
  # The version id of the one updated row with the same fingerprint. Among rows
  # that differ only in name, the unchanged name decides.
  successor <- function(column) {
    update_keys <- fingerprint(update, column)
    vapply(seq_len(nrow(lost)), function(i) {
      hits <- which(update_keys == fingerprint(lost[i, ], column))
      if (length(hits) > 1) {
        hits <- hits[update$disease_ontology_name[hits] %in% lost$disease_ontology_name[i]]
      }
      if (length(hits) == 1) as.character(update$disease_ontology_id_version[hits]) else NA_character_
    }, character(1))
  }
  by_id <- successor("disease_ontology_id")
  by_name <- successor("disease_ontology_name")

  auto_fixes <- tibble::tibble(
    old_version = as.character(lost$disease_ontology_id_version),
    new_version = dplyr::coalesce(by_id, by_name),
    fix_type = ifelse(is.na(by_id), "name_fingerprint", "id_fingerprint"),
    disease_ontology_name = lost$disease_ontology_name,
    hgnc_id = lost$hgnc_id,
    hpo_mode_of_inheritance_term = lost$hpo_mode_of_inheritance_term
  )
  has_successor <- !is.na(auto_fixes$new_version)
  fixable <- has_successor & !auto_fixes$old_version %in% ontology_colliding_fixes(
    auto_fixes[has_successor, ], entity_ontology_set
  )
  auto_fixes <- auto_fixes[fixable, ]
  unresolved <- tibble::as_tibble(lost) |>
    dplyr::mutate(reason = ifelse(has_successor, "duplicate_entity", "no_successor")) |>
    dplyr::filter(!fixable)
  visible <- is.null(blocking_versions) |
    unresolved$disease_ontology_id_version %in% blocking_versions
  # Only a row that is gone can stay as it is; one with a new meaning cannot.
  kept_before <- (unresolved[["is_active"]] %||% rep(1, nrow(unresolved))) %in% 0 &
    !unresolved$disease_ontology_id_version %in% update$disease_ontology_id_version
  critical <- unresolved[visible & !kept_before, ]
  accepted <- unresolved[visible & kept_before, ]
  retained <- unresolved[!visible, ]

  list(
    auto_fixes = auto_fixes,
    critical = critical,
    accepted = accepted,
    retained = retained,
    summary = list(
      total_affected = sum(gone | repurposed | renamed),
      auto_fixable = nrow(auto_fixes),
      truly_critical = nrow(critical),
      accepted = nrow(accepted),
      retained = nrow(retained)
    )
  )
}


#' Extract purely-additive ontology terms
#'
#' Returns rows of the freshly-built ontology set whose
#' `disease_ontology_id_version` does not yet exist in the current set. This is
#' net-new versions, which includes BOTH brand-new diseases AND a new version of
#' an already-present (possibly entity-referenced) disease — the version string
#' differs, so it is absent from current. Inserting them is FK-safe because no
#' existing row is modified or removed: an entity that references the OLD version
#' keeps pointing at the retained old row, and Force Apply reconciles the
#' superseding version later. The insert can never break an entity FK.
#'
#' @param disease_ontology_set_update Freshly built ontology set (tibble).
#' @param disease_ontology_set_current Current ontology set (tibble; needs
#'   `disease_ontology_id_version`).
#' @return Tibble subset of `disease_ontology_set_update` (same columns); 0 rows
#'   when nothing is additive.
#' @export
extract_additive_ontology_terms <- function(disease_ontology_set_update,
                                            disease_ontology_set_current) {
  existing <- unique(as.character(disease_ontology_set_current$disease_ontology_id_version))
  disease_ontology_set_update %>%
    dplyr::filter(!(as.character(disease_ontology_id_version) %in% existing))
}


#' Process and Combine Ontology Data
#'
#' This function processes MONDO and OMIM ontology data, combines them, and
#' returns the combined dataset. If a recent CSV file exists, it loads that;
#' otherwise, it regenerates the data and saves it as a CSV file.
#'
#' Uses the genemap2.txt-based workflow for OMIM data (includes gene-disease-inheritance data).
#' Also downloads and applies MONDO SSSOM mappings for OMIM-to-MONDO equivalence.
#'
#' @param hgnc_list A tibble containing non-alternative loci gene data (columns: hgnc_id, symbol).
#' @param mode_of_inheritance_list A tibble containing mode of inheritance data.
#' @param max_file_age Numeric, maximum age in months for combined ontology and
#'   OMIM mim2gene cache reuse. Use 0 to force fresh source downloads.
#' @param output_path String, the path where the output CSV file will be stored.
#' @param progress_callback Optional function for async progress reporting.
#'   Called with (step, message, current, total) parameters.
#' @param existing_versions Current disease_ontology_set rows, so that rows that
#'   exist already keep their version id.
#' @return A tibble containing the combined ontology dataset.
#'
#' @examples
#' \dontrun{
#'   moi_list <- read_csv("path/to/moi_list.csv")
#'   non_alt_loci_set <- read_csv("path/to/non_alt_loci_set.csv")
#'   combined_ontology_data <- process_combine_ontology(non_alt_loci_set, moi_list, 3, "data/")
#'
#'   # With progress callback (for async jobs)
#'   combined_ontology_data <- process_combine_ontology(
#'     non_alt_loci_set, moi_list, 3, "data/",
#'     progress_callback = function(step, message, current, total) {
#'       base::message(sprintf("%s: %d/%d", message, current, total))
#'     }
#'   )
#' }
#'
#' @export
process_combine_ontology <- function(hgnc_list, mode_of_inheritance_list, max_file_age = 3,
                                     output_path = "data/", progress_callback = NULL,
                                     existing_versions = NULL) {
  csv_file_name <- paste0(output_path, "disease_ontology_set.", format(Sys.Date(), "%Y-%m-%d"), ".csv")

  # Check if file exists and is not too old. max_file_age = 0 is the manual
  # refresh path and must bypass the combined ontology CSV cache.
  if (max_file_age > 0 && check_file_age("disease_ontology_set", output_path, max_file_age)) {
    return(read_csv(get_newest_file("disease_ontology_set", output_path), na = "NULL")) # Load and return the existing tibble # nolint: line_length_linter
  } else {
    # Process ontology if file is too old or doesn't exist
    mondo_terms <- process_mondo_ontology()

    # Process OMIM ontology using new mim2gene + JAX API workflow
    omim_terms <- process_omim_ontology(
      hgnc_list, mode_of_inheritance_list, max_file_age, progress_callback,
      existing_versions = existing_versions
    )

    # Get ontology mappings from MONDO OBO file
    config_vars <- list(
      hpo_obo_url = "https://github.com/obophenotype/human-phenotype-ontology/releases/download/v2025-01-16/hp.obo",
      mpo_obo_url = "https://github.com/mgijax/mammalian-phenotype-ontology/releases/download/v2025-01-30/mp.obo",
      mondo_obo_url = "https://github.com/monarch-initiative/mondo/releases/download/v2025-02-04/mondo-base.obo",
      download_path = "data/"
    )
    mondo_ontology <- get_ontology_object("mondo", config_vars)
    mondo_mappings <- get_mondo_mappings(mondo_ontology)

    # make mappings for specific joins
    # this splits columns with multiple values (separated by ";") into multiple rows for OMIM
    # then it groups by OMIM summarizes the other columns (";" separated) ommiting NA values
    mondo_mappings_omim <- mondo_mappings %>%
      dplyr::filter(OMIM != "NA") %>%
      separate_rows(OMIM, sep = ";") %>%
      unique() %>%
      group_by(OMIM) %>%
      summarize(
        MONDO = ifelse(all(is.na(MONDO)), NA, paste0(na.omit(unique(MONDO)), collapse = ";")),
        DOID = ifelse(all(is.na(DOID)), NA, paste0(na.omit(unique(DOID)), collapse = ";")),
        Orphanet = ifelse(all(is.na(Orphanet)), NA, paste0(na.omit(unique(Orphanet)), collapse = ";")),
        EFO = ifelse(all(is.na(EFO)), NA, paste0(na.omit(unique(EFO)), collapse = ";")),
        .groups = "drop"
      )

    # Combine data
    omim_terms_mappings <- left_join(omim_terms, mondo_mappings_omim, by = c("disease_ontology_id_version" = "OMIM"))

    mondo_terms_mappings <- left_join(mondo_terms, mondo_mappings, by = c("disease_ontology_id_version" = "MONDO"))

    disease_ontology_set <- bind_rows(mondo_terms_mappings, omim_terms_mappings) %>%
      dplyr::select(-OMIM) %>%
      mutate(is_active = TRUE, update_date = format(Sys.Date(), "%Y-%m-%d"))

    # Download and apply MONDO SSSOM mappings for OMIM-to-MONDO equivalence
    # This enriches the MONDO column for mim2gene entries via vectorized join
    if (!is.null(progress_callback)) {
      progress_callback(
        step = "Applying MONDO SSSOM mappings",
        message = "Applying MONDO SSSOM mappings",
        current = 4,
        total = 4
      )
    }
    mondo_sssom_file <- download_mondo_sssom(paste0(output_path, "mondo_mappings/"))
    mondo_sssom <- parse_mondo_sssom(mondo_sssom_file)
    disease_ontology_set <- add_mondo_mappings_to_ontology(disease_ontology_set, mondo_sssom)

    # Save the result as a CSV file
    write_csv(disease_ontology_set, file = csv_file_name, na = "NULL")

    # Return the tibble
    return(disease_ontology_set)
  }
}


#' Process MONDO ontology and save the mapping as a CSV file, then return the mapping tibble.
#'
#' This function processes the MONDO ontology to get all descendant terms and their mappings.
#' If a recent CSV file exists, it loads that; otherwise, it saves the data as a CSV file.
#' The function then returns the mappings as a tibble with specified columns.
#'
#' @param mondo_ontology The MONDO ontology object.
#' @param max_age Integer, maximum age of the file in months before regeneration.
#' @param output_path String, the path where the output CSV file will be stored.
#' @param columns_to_return List of column names to return. If NULL, all columns are returned.
#' @return A tibble containing the ontology mapping.
#'
#' @examples
#' \dontrun{
#'   mondo_ontology <- get_ontology_object("mondo", config_vars, 1)
#'   mondo_mappings <- get_mondo_mappings(mondo_ontology, 1, "data/", columns_to_return = c("MONDO", "DOID")) # nolint: line_length_linter
#' }
#'
#' @export
# nolint start: line_length_linter
get_mondo_mappings <- function(mondo_ontology, max_age = 1, output_path = "data/", columns_to_return = c("OMIM", "MONDO", "DOID", "Orphanet", "EFO")) {
# nolint end
  csv_file_name <- paste0(output_path, "mondo_ontology_mapping.", format(Sys.Date(), "%Y-%m-%d"), ".csv")

  # Check if file exists and is not too old
  if (check_file_age("mondo_ontology_mapping", output_path, 1)) {
    mappings_tibble <- read_csv(get_newest_file("mondo_ontology_mapping", output_path), na = "NULL") # Load the existing tibble # nolint: line_length_linter
  } else {
    # Process ontology if file is too old or doesn't exist
    all_terms <- get_descendants(ontology = mondo_ontology, roots = "MONDO:0000001")
    all_terms_tibble <- all_terms %>%
      tidyr::as_tibble() %>%
      dplyr::select(MONDO = value)

    all_terms_tibble_mapping <- all_terms_tibble %>%
      {
        # Guard rowwise operations against empty tibble
        if (nrow(.) > 0) {
          rowwise(.) %>%
            mutate(mappings = list(get_term_property(ontology = mondo_ontology, property = "xref", term = MONDO))) %>%
            ungroup()
        } else {
          mutate(., mappings = list())
        }
      }

    mappings_tibble <- all_terms_tibble_mapping %>%
      unnest(mappings) %>%
      mutate(ontology = str_split(mappings, ":", simplify = TRUE)[, 1]) %>%
      pivot_wider(names_from = ontology, values_from = mappings, values_fn = function(x) paste(x, collapse = ";"))

    # Save the result as a CSV file
    write_csv(mappings_tibble, file = csv_file_name, na = "NULL")
  }

  # Return only the specified columns, or all columns if `columns_to_return` is NULL
  if (!is.null(columns_to_return)) {
    return(mappings_tibble %>% dplyr::select(all_of(columns_to_return)))
  } else {
    return(mappings_tibble)
  }
}


#' Process MONDO Ontology Data
#'
#' This function processes the MONDO ontology data from a specified file.
#' It reads the MONDO terms file and formats it for further use.
#'
#' @param mondo_file The file path to the MONDO terms file.
#' @return A tibble containing processed data from the MONDO ontology.
#'
#' @examples
#' \dontrun{
#'   processed_mondo_data <- process_mondo_ontology("data/mondo_terms/mondo_terms.txt")
#' }
#'
#' @export
process_mondo_ontology <- function(mondo_file = "data/mondo_terms/mondo_terms.txt") {
  # Get current date in YYYY-MM-DD format
  mondo_file_date <- format(Sys.Date(), "%Y-%m-%d")

  # Static file approach used for MONDO terms to maintain stability
  # Dynamic extraction from ontology object would require complex term filtering
  # Current curated file contains validated NDD-relevant MONDO terms
  # Full ontology contains 50k+ terms - static file ensures consistency
  mondo_terms <- read_delim(mondo_file, "\t", col_names = TRUE) %>%
    mutate(disease_ontology_source = "mondo") %>%
    mutate(disease_ontology_date = mondo_file_date) %>%
    mutate(disease_ontology_is_specific = FALSE) %>%
    mutate(hgnc_id = NA) %>%
    mutate(hpo_mode_of_inheritance_term = NA) %>%
    mutate(disease_ontology_id_version = disease_ontology_id) %>%
    dplyr::select(disease_ontology_id_version, disease_ontology_id, disease_ontology_name, disease_ontology_source, disease_ontology_date, disease_ontology_is_specific, hgnc_id, hpo_mode_of_inheritance_term) # nolint: line_length_linter
}


#' Process OMIM Ontology Data
#'
#' This function processes the OMIM ontology data using the genemap2.txt-based workflow.
#' It downloads genemap2.txt from OMIM, parses the file for gene-disease-inheritance data,
#' and builds the OMIM ontology set matching the database schema.
#'
#' Also downloads mim2gene.txt for deprecation tracking (moved/removed entries).
#'
#' @param hgnc_list A tibble of HGNC gene symbols and corresponding identifiers (columns: hgnc_id, symbol).
#' @param moi_list A tibble of mode of inheritance terms for HPO mapping.
#' @param max_file_age Numeric, maximum age in months for the mim2gene
#'   deprecation cache (default: 3). Use 0 to force a fresh mim2gene download.
#' @param progress_callback Optional function for async progress reporting.
#'   Called with (step, message, current, total) parameters.
#' @return A tibble containing processed data from the OMIM ontology.
#'
#' @details
#' This workflow:
#' 1. Downloads genemap2.txt (primary data source with gene-disease-inheritance data)
#' 2. Parses genemap2.txt to extract phenotype entries
#' 3. Builds ontology set with inheritance mode mapping via build_omim_from_genemap2()
#' 4. Downloads mim2gene.txt for deprecation tracking (secondary, for moved/removed MIMs)
#'
#' @examples
#' \dontrun{
#'   hgnc_list <- read_csv("path/to/hgnc_list.csv")
#'   moi_list <- read_csv("path/to/moi_list.csv")
#'   processed_omim_data <- process_omim_ontology(hgnc_list, moi_list)
#'
#'   # With progress callback (for async jobs)
#'   processed_omim_data <- process_omim_ontology(
#'     hgnc_list, moi_list, 3,
#'     progress_callback = function(step, message, current, total) {
#'       base::message(sprintf("%s: %d/%d", message, current, total))
#'     }
#'   )
#' }
#'
#' @export
process_omim_ontology <- function(hgnc_list, moi_list, max_file_age = 3,
                                  progress_callback = NULL, existing_versions = NULL) {
  # Step 1: Download genemap2.txt (Phase 76 shared infrastructure)
  if (!is.null(progress_callback)) {
    progress_callback(
      step = "Downloading genemap2.txt",
      message = "Downloading genemap2.txt",
      current = 1,
      total = 4
    )
  }
  genemap2_file <- download_genemap2("data/", force = FALSE)

  # Step 2: Parse genemap2 (Phase 76 shared function)
  if (!is.null(progress_callback)) {
    progress_callback(
      step = "Parsing genemap2.txt",
      message = "Parsing genemap2.txt",
      current = 2,
      total = 4
    )
  }
  genemap2_parsed <- parse_genemap2(genemap2_file)

  # Step 3: Build ontology set with inheritance mapping
  if (!is.null(progress_callback)) {
    progress_callback(
      step = "Building OMIM ontology set from genemap2",
      message = "Building OMIM ontology set from genemap2",
      current = 3,
      total = 4
    )
  }
  omim_terms <- build_omim_from_genemap2(genemap2_parsed, hgnc_list, moi_list, existing_versions)

  # Step 4: Download mim2gene.txt for deprecation tracking (ONTO-06)
  # mim2gene.txt is free/public (no auth needed) and tracks moved/removed entries
  if (!is.null(progress_callback)) {
    progress_callback(
      step = "Downloading mim2gene.txt for deprecation tracking",
      message = "Downloading mim2gene.txt for deprecation tracking",
      current = 4,
      total = 4
    )
  }
  tryCatch({
    mim2gene_max_age_days <- max(0, ceiling(max_file_age * 30))
    mim2gene_file <- download_mim2gene("data/", force = FALSE, max_age_days = mim2gene_max_age_days)
    mim2gene_data <- parse_mim2gene(mim2gene_file)
    deprecated_mims <- get_deprecated_mim_numbers(mim2gene_data)
    if (length(deprecated_mims) > 0) {
      message(sprintf(
        "[OMIM] Found %d deprecated (moved/removed) MIM entries in mim2gene.txt",
        length(deprecated_mims)
      ))
    }
  }, error = function(e) {
    warning(sprintf(
      "[OMIM] Could not download mim2gene.txt for deprecation tracking: %s",
      e$message
    ))
  })

  # Save debug/cache CSV
  omim_file_date <- format(Sys.Date(), "%Y-%m-%d")
  csv_file_path <- paste0("results/ontology/omim_genemap2.", omim_file_date, ".csv")
  if (!dir.exists("results/ontology")) {
    dir.create("results/ontology", recursive = TRUE)
  }
  write_csv(omim_terms, file = csv_file_path, na = "NULL")

  return(omim_terms)
}
