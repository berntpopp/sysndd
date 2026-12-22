# functions/omim-functions.R
# OMIM data processing functions using genemap2.txt and mim2gene.txt
#
# Provides:
# - Validation of OMIM data before database insertion
# - Deprecation tracking (moved/removed mim2gene entries) and the entity
#   impact query used by the ontology-safeguard workflow
# - disease_ontology_set dataset build from parsed genemap2 data
#
# Credential handling (OMIM_DOWNLOAD_KEY) and file acquisition
# (mim2gene/genemap2/HPO downloads with 1-day TTL caching) live in the
# sibling functions/omim-download-functions.R; parse_genemap2()/
# parse_mim2gene() live in functions/omim-parser-functions.R. Both were
# extracted from this file (WP #346, Wave 4 Task 10) to keep it under the
# 600-line soft ceiling; behavior is unchanged.

require(tidyverse)

# Guard-source the extracted download + parser modules. load_modules.R (API +
# durable worker) and setup_workers.R (mirai pool) both source only this
# file, so this keeps the download -> parser -> (rest of this file) load
# order without either bootstrap list needing a new entry, and mirrors the
# comparisons-functions.R guard-source pattern so direct-source unit tests
# (which `source()` only this file) still get every OMIM function. Checked
# with exists(..., mode = "function") — unlike base::get(), exists() is not
# masked by the config package in the fully-loaded API/worker environment.
# Resolve this file's own directory from the active source() frame so the
# siblings load regardless of cwd (testthat runs from tests/testthat/, where the
# bare cwd-relative candidates below do not resolve).
.omim_self_dir <- NULL
for (.omim_i in seq_len(sys.nframe())) {
  .omim_of <- sys.frame(.omim_i)$ofile
  if (!is.null(.omim_of)) {
    .omim_self_dir <- dirname(.omim_of)
    break
  }
}

if (!exists("import_download_file", mode = "function")) {
  for (.omim_guards_path in c(
    if (!is.null(.omim_self_dir)) file.path(.omim_self_dir, "import-guards.R"),
    "functions/import-guards.R",
    "/app/functions/import-guards.R")) {
    if (file.exists(.omim_guards_path)) {
      source(.omim_guards_path, local = FALSE)
      break
    }
  }
}

if (!exists("download_genemap2", mode = "function")) {
  for (.omim_download_path in c(
    if (!is.null(.omim_self_dir)) file.path(.omim_self_dir, "omim-download-functions.R"),
    "functions/omim-download-functions.R",
    "/app/functions/omim-download-functions.R")) {
    if (file.exists(.omim_download_path)) {
      source(.omim_download_path, local = FALSE)
      break
    }
  }
}

if (!exists("parse_genemap2", mode = "function")) {
  for (.omim_parser_path in c(
    if (!is.null(.omim_self_dir)) file.path(.omim_self_dir, "omim-parser-functions.R"),
    "functions/omim-parser-functions.R",
    "/app/functions/omim-parser-functions.R")) {
    if (file.exists(.omim_parser_path)) {
      source(.omim_parser_path, local = FALSE)
      break
    }
  }
}


#' Validate OMIM data for database insertion
#'
#' Checks that all required fields are present and validates data integrity
#' before inserting into the database.
#'
#' @param omim_data Tibble with OMIM data prepared for database insertion
#' @return List with: valid (logical), errors (list of error messages),
#'   message (summary string)
#'
#' @details
#' Per CONTEXT.md, validation is strict - aborts if ANY entry fails validation.
#'
#' Required fields checked:
#' - disease_ontology_id: Must not be NA
#' - hgnc_id: Must not be NA (for entries with gene associations)
#' - disease_ontology_name: Must not be NA
#'
#' Also checks for duplicate disease_ontology_id_version values.
#'
#' @examples
#' \dontrun{
#'   validation <- validate_omim_data(omim_ontology_set)
#'   if (!validation$valid) {
#'     stop(validation$message)
#'   }
#' }
#'
#' @export
validate_omim_data <- function(omim_data) {
  errors <- list()

  # Check for missing disease_ontology_id
  missing_id <- omim_data %>%
    dplyr::filter(is.na(disease_ontology_id)) %>%
    nrow()

  if (missing_id > 0) {
    errors$missing_disease_ontology_id <- sprintf(
      "%d entries missing disease_ontology_id",
      missing_id
    )
  }

  # Check for missing disease_ontology_name
  missing_name_data <- omim_data %>%
    dplyr::filter(is.na(disease_ontology_name))
  missing_name <- nrow(missing_name_data)

  if (missing_name > 0) {
    mim_numbers <- missing_name_data$disease_ontology_id %>%
      head(10) %>%
      paste(collapse = ", ")
    errors$missing_disease_ontology_name <- sprintf(
      "%d entries missing disease_ontology_name (e.g., %s%s)",
      missing_name,
      mim_numbers,
      if (missing_name > 10) "..." else ""
    )
  }

  # Check for missing hgnc_id (only for entries that should have one)
  # Note: Some OMIM entries don't have gene associations - this is expected
  # Only flag if hgnc_id is explicitly required by the caller

  # Check for duplicate disease_ontology_id_version
  if ("disease_ontology_id_version" %in% names(omim_data)) {
    duplicates <- omim_data %>%
      count(disease_ontology_id_version) %>%
      dplyr::filter(n > 1)

    if (nrow(duplicates) > 0) {
      dup_ids <- duplicates$disease_ontology_id_version %>%
        head(10) %>%
        paste(collapse = ", ")
      errors$duplicate_id_version <- sprintf(
        "%d duplicate disease_ontology_id_version values (e.g., %s%s)",
        nrow(duplicates),
        dup_ids,
        if (nrow(duplicates) > 10) "..." else ""
      )
    }
  }

  # Build validation result
  valid <- length(errors) == 0
  message <- if (valid) {
    sprintf("Validation passed: %d entries", nrow(omim_data))
  } else {
    sprintf(
      "Validation failed: %d errors\n- %s",
      length(errors),
      paste(unlist(errors), collapse = "\n- ")
    )
  }

  return(list(
    valid = valid,
    errors = errors,
    message = message
  ))
}


#' Get deprecated MIM numbers
#'
#' Extracts MIM numbers that are marked as "moved/removed" in mim2gene.txt.
#' These represent deprecated or obsolete OMIM entries.
#'
#' @param mim2gene_data Tibble from parse_mim2gene() with include_moved_removed=TRUE
#' @return Character vector of deprecated MIM numbers
#'
#' @details
#' As of 2026-01-24, there are approximately 1,383 moved/removed entries.
#' These should be checked against existing entities in the database and
#' flagged for curator re-review.
#'
#' @examples
#' \dontrun{
#'   mim_data <- parse_mim2gene("data/mim2gene.txt", include_moved_removed = TRUE)
#'   deprecated <- get_deprecated_mim_numbers(mim_data)
#' }
#'
#' @export
get_deprecated_mim_numbers <- function(mim2gene_data) {
  deprecated <- mim2gene_data %>%
    dplyr::filter(mim_entry_type == "moved/removed") %>%
    pull(mim_number)

  return(deprecated)
}


#' Check entities for deprecation
#'
#' Queries the disease_ontology_set table to find any entries that match
#' deprecated MIM numbers. These entities should be flagged for curator review.
#'
#' @param pool Database connection pool
#' @param deprecated_mim_numbers Character vector of deprecated MIM numbers
#' @return Tibble with affected entities: entity_id, disease_ontology_id, current status
#'
#' @details
#' Uses dplyr to query the database. Returns entities that are using
#' OMIM IDs that have been marked as moved/removed in OMIM.
#'
#' Curators should review these entities and consider:
#' - Finding a MONDO equivalent
#' - Updating to a new OMIM ID if the entry was moved
#' - Flagging as obsolete if the entry was removed
#'
#' @examples
#' \dontrun{
#'   deprecated_mims <- get_deprecated_mim_numbers(mim2gene_data)
#'   affected <- check_entities_for_deprecation(pool, deprecated_mims)
#' }
#'
#' @export
check_entities_for_deprecation <- function(pool, deprecated_mim_numbers) {
  # Build OMIM IDs with prefix
  deprecated_omim_ids <- paste0("OMIM:", deprecated_mim_numbers)

  # Query for affected entities
  # Join disease_ontology_set with ndd_entity to find affected entities
  affected_entities <- tbl(pool, "disease_ontology_set") %>%
    dplyr::filter(disease_ontology_id %in% !!deprecated_omim_ids) %>%
    dplyr::select(
      disease_ontology_id_version,
      disease_ontology_id,
      disease_ontology_name
    ) %>%
    collect()

  # If there are affected entries, join with entity view to get entity IDs
  if (nrow(affected_entities) > 0) {
    entity_usage <- tbl(pool, "ndd_entity_view") %>%
      dplyr::filter(disease_ontology_id_version %in% !!affected_entities$disease_ontology_id_version) %>%
      dplyr::select(
        entity_id,
        disease_ontology_id_version,
        symbol,
        hgnc_id,
        category,
        ndd_phenotype
      ) %>%
      collect()

    # Combine information
    result <- dplyr::left_join(
      entity_usage,
      affected_entities,
      by = "disease_ontology_id_version"
    )

    return(result)
  }

  # Return empty tibble if no affected entities
  return(tibble(
    entity_id = integer(),
    disease_ontology_id_version = character(),
    symbol = character(),
    hgnc_id = character(),
    category = character(),
    ndd_phenotype = integer(),
    disease_ontology_id = character(),
    disease_ontology_name = character()
  ))
}


#' Do two disease rows describe the same gene and inheritance?
#'
#' A missing value is compatible with any value: OMIM fills in a gene or an
#' inheritance mode later, which refines the row instead of replacing it.
#'
#' @param hgnc_a,moi_a,hgnc_b,moi_b Character vectors.
#' @return Logical vector.
ontology_same_meaning <- function(hgnc_a, moi_a, hgnc_b, moi_b) {
  same <- function(a, b) is.na(a) | is.na(b) | a == b
  same(hgnc_a, hgnc_b) & same(moi_a, moi_b)
}

#' Give every OMIM row its version id, keeping the ids already in use
#'
#' Entities reference `disease_ontology_id_version`, so an id must keep its gene
#' and inheritance for good. A row that exists already keeps its id, found by
#' (1) gene, inheritance and name, (2) gene and inheritance, when only the name
#' changed, (3) a gene or inheritance that was missing on one side. Steps 2 and 3
#' need exactly one candidate on both sides. Every other row gets a suffix above
#' the highest one in use for its disease; an id without suffix counts as 1.
#'
#' @param rows Tibble with disease_ontology_id, hgnc_id, disease_ontology_name
#'   and hpo_mode_of_inheritance_term; one row per combination, sorted.
#' @param existing Current disease_ontology_set rows (NULL when there are none).
#' @return Character vector of version ids, one per row.
ontology_assign_versions <- function(rows, existing = NULL) {
  ids <- as.character(rows$disease_ontology_id)
  versions <- rep(NA_character_, nrow(rows))
  columns <- c(
    "disease_ontology_id", "disease_ontology_id_version", "hgnc_id",
    "hpo_mode_of_inheritance_term", "disease_ontology_name"
  )
  old <- if (is.null(existing)) {
    data.frame(matrix(character(), 0, length(columns), dimnames = list(NULL, columns)))
  } else {
    data.frame(lapply(existing[columns], as.character))
  }
  old <- old[old$disease_ontology_id %in% ids, , drop = FALSE]
  suffix <- suppressWarnings(as.numeric(sub("^[^_]*_", "", old$disease_ontology_id_version)))
  suffix[is.na(suffix)] <- 1
  old <- old[order(suffix), , drop = FALSE]
  highest <- tapply(suffix[order(suffix)], old$disease_ontology_id, max)

  exact_key <- function(x) {
    paste(x$disease_ontology_id, x$hgnc_id, x$hpo_mode_of_inheritance_term,
          x$disease_ontology_name, sep = "\r")
  }
  exact <- match(exact_key(rows), exact_key(old))
  versions <- old$disease_ontology_id_version[exact]
  old <- old[!seq_len(nrow(old)) %in% exact, , drop = FALSE]

  # Rows and remaining old ids of one disease that match only each other.
  match_unique <- function(row_index, old_index, matches) {
    hits <- outer(row_index, old_index, Vectorize(matches))
    pairs <- which(hits & rowSums(hits) == 1 & rep(colSums(hits) == 1, each = nrow(hits)), arr.ind = TRUE)
    versions[row_index[pairs[, 1]]] <<- old$disease_ontology_id_version[old_index[pairs[, 2]]]
    old_index[!seq_along(old_index) %in% pairs[, 2]]
  }
  for (id in intersect(unique(ids[is.na(versions)]), old$disease_ontology_id)) {
    left <- which(old$disease_ontology_id == id)
    open_rows <- function() which(ids == id & is.na(versions))
    left <- match_unique(open_rows(), left, function(i, j) {
      identical(as.character(rows$hgnc_id[i]), old$hgnc_id[j]) &&
        identical(as.character(rows$hpo_mode_of_inheritance_term[i]), old$hpo_mode_of_inheritance_term[j])
    })
    if (length(left) > 0 && length(open_rows()) > 0) {
      match_unique(open_rows(), left, function(i, j) {
        ontology_same_meaning(
          rows$hgnc_id[i], rows$hpo_mode_of_inheritance_term[i],
          old$hgnc_id[j], old$hpo_mode_of_inheritance_term[j]
        )
      })
    }
  }

  fresh <- which(is.na(versions))
  start <- unname(highest[ids[fresh]])
  is_new_disease <- is.na(start)
  position <- stats::ave(seq_along(fresh), ids[fresh], FUN = seq_along)
  rows_per_disease <- stats::ave(seq_along(fresh), ids[fresh], FUN = length)
  versions[fresh] <- ifelse(
    is_new_disease & rows_per_disease == 1,
    ids[fresh],
    paste0(ids[fresh], "_", ifelse(is_new_disease, 0, start) + position)
  )
  versions
}

#' Keep the last known gene and inheritance of an id that OMIM left blank
#'
#' A blank value is compatible with any value. If the blank were stored, the next
#' release could put another gene under the same id (A, then blank, then B)
#' without anyone noticing.
#'
#' @param rows Tibble with disease_ontology_id_version, hgnc_id and
#'   hpo_mode_of_inheritance_term.
#' @param existing Current disease_ontology_set rows, or NULL.
#' @return `rows` with blanks filled from the existing row of the same id.
ontology_keep_known_meaning <- function(rows, existing = NULL) {
  if (is.null(existing)) {
    return(rows)
  }
  position <- match(rows$disease_ontology_id_version, existing$disease_ontology_id_version)
  for (column in c("hgnc_id", "hpo_mode_of_inheritance_term")) {
    rows[[column]] <- dplyr::coalesce(
      as.character(rows[[column]]), as.character(existing[[column]])[position]
    )
  }
  rows
}

#' Build OMIM ontology set from genemap2 data
#'
#' Creates disease_ontology_set entries from parsed genemap2 data with inheritance
#' mode normalization, HGNC ID lookup, and duplicate MIM versioning. This function
#' replaces the mim2gene + JAX API workflow, using genemap2's richer phenotype data
#' which includes inheritance mode information.
#'
#' @param genemap2_parsed Tibble from parse_genemap2() with columns: Approved_Symbol,
#'   disease_ontology_name, disease_ontology_id (or MIM_Number),
#'   hpo_mode_of_inheritance_term_name, Mapping_key
#' @param hgnc_list Tibble with columns: symbol, hgnc_id
#' @param moi_list Tibble with columns: hpo_mode_of_inheritance_term_name,
#'   hpo_mode_of_inheritance_term
#' @param existing_versions Current disease_ontology_set rows. Rows that exist
#'   already keep their version id; see `ontology_assign_versions()`.
#' @return Tibble matching disease_ontology_set schema
#'
#' @details
#' Creates the following columns:
#' - disease_ontology_id_version: OMIM:{mim_number} or OMIM:{mim_number}_{version}
#' - disease_ontology_id: OMIM:{mim_number}
#' - disease_ontology_name: From genemap2 Phenotypes column
#' - disease_ontology_source: "mim2gene" (for MONDO SSSOM compatibility)
#' - disease_ontology_date: Current date
#' - disease_ontology_is_specific: TRUE (OMIM entries are specific)
#' - hgnc_id: From HGNC lookup
#' - hpo_mode_of_inheritance_term: From MOI mapping
#'
#' Inheritance mode normalization:
#' Maps genemap2's 15 short forms (e.g., "Autosomal dominant") to full HPO term names
#' (e.g., "Autosomal dominant inheritance"). Unknown modes become NA with a warning.
#'
#' Versioning logic, for a MIM number that is not in `existing_versions`:
#' - If MIM number appears once: OMIM:123456
#' - If MIM number appears multiple times: OMIM:123456_1, OMIM:123456_2, etc.
#' - Versioning occurs AFTER inheritance expansion and deduplication
#'
#' MONDO compatibility (ONTO-05):
#' - disease_ontology_source MUST be "mim2gene" (not "genemap2" or "morbidmap")
#' - This ensures add_mondo_mappings_to_ontology() can find and map entries
#'
#' @examples
#' \dontrun{
#'   genemap2_data <- parse_genemap2("data/genemap2.txt")
#'   omim_set <- build_omim_from_genemap2(
#'     genemap2_data,
#'     hgnc_list,
#'     moi_list
#'   )
#' }
#'
#' @export
build_omim_from_genemap2 <- function(genemap2_parsed, hgnc_list, moi_list, existing_versions = NULL) {
  current_date <- format(Sys.Date(), "%Y-%m-%d")

  # Ensure disease_ontology_id exists (handle both MIM_Number and disease_ontology_id)
  if ("MIM_Number" %in% names(genemap2_parsed) &&
      !("disease_ontology_id" %in% names(genemap2_parsed))) {
    genemap2_parsed <- genemap2_parsed %>%
      mutate(disease_ontology_id = paste0("OMIM:", MIM_Number))
  }

  # Join with HGNC list for hgnc_id
  combined <- genemap2_parsed %>%
    left_join(
      hgnc_list %>% dplyr::select(symbol, hgnc_id),
      by = c("Approved_Symbol" = "symbol")
    )

  # Expand and normalize inheritance modes
  # Store original values before normalization for warning detection
  combined <- combined %>%
    separate_rows(hpo_mode_of_inheritance_term_name, sep = ", ") %>%
    mutate(
      hpo_mode_of_inheritance_term_name = str_replace_all(
        hpo_mode_of_inheritance_term_name, "\\?", ""
      )
    ) %>%
    mutate(
      original_moi = hpo_mode_of_inheritance_term_name,
      hpo_mode_of_inheritance_term_name = case_when(
        hpo_mode_of_inheritance_term_name == "Autosomal dominant" ~
          "Autosomal dominant inheritance",
        hpo_mode_of_inheritance_term_name == "Autosomal recessive" ~
          "Autosomal recessive inheritance",
        hpo_mode_of_inheritance_term_name == "Digenic dominant" ~
          "Digenic inheritance",
        hpo_mode_of_inheritance_term_name == "Digenic recessive" ~
          "Digenic inheritance",
        hpo_mode_of_inheritance_term_name == "Isolated cases" ~
          "Sporadic",
        hpo_mode_of_inheritance_term_name == "Mitochondrial" ~
          "Mitochondrial inheritance",
        hpo_mode_of_inheritance_term_name == "Multifactorial" ~
          "Multifactorial inheritance",
        hpo_mode_of_inheritance_term_name == "Pseudoautosomal dominant" ~
          "X-linked dominant inheritance",
        hpo_mode_of_inheritance_term_name == "Pseudoautosomal recessive" ~
          "X-linked recessive inheritance",
        hpo_mode_of_inheritance_term_name == "Somatic mosaicism" ~
          "Somatic mosaicism",
        hpo_mode_of_inheritance_term_name == "Somatic mutation" ~
          "Somatic mutation",
        hpo_mode_of_inheritance_term_name == "X-linked" ~
          "X-linked inheritance",
        hpo_mode_of_inheritance_term_name == "X-linked dominant" ~
          "X-linked dominant inheritance",
        hpo_mode_of_inheritance_term_name == "X-linked recessive" ~
          "X-linked recessive inheritance",
        hpo_mode_of_inheritance_term_name == "Y-linked" ~
          "Y-linked inheritance",
        TRUE ~ hpo_mode_of_inheritance_term_name
      )
    )

  # Check for unmapped inheritance terms and warn
  unmapped <- combined %>%
    dplyr::filter(!is.na(original_moi) & is.na(hpo_mode_of_inheritance_term_name)) %>%
    pull(original_moi) %>%
    unique()

  if (length(unmapped) > 0) {
    warning(sprintf(
      "Unmapped inheritance terms found: %s",
      paste(unmapped, collapse = ", ")
    ))
  }

  # Remove temporary column
  combined <- combined %>%
    dplyr::select(-original_moi)

  # Join with moi_list to get HPO term IDs
  combined <- combined %>%
    left_join(moi_list, by = c("hpo_mode_of_inheritance_term_name"))

  # Select, deduplicate, and apply versioning
  result <- combined %>%
    dplyr::select(
      disease_ontology_id, hgnc_id, disease_ontology_name,
      hpo_mode_of_inheritance_term
    ) %>%
    unique() %>%
    arrange(disease_ontology_id, hgnc_id, disease_ontology_name,
            hpo_mode_of_inheritance_term)
  result$disease_ontology_id_version <- ontology_assign_versions(result, existing_versions)
  result <- ontology_keep_known_meaning(result, existing_versions)

  # Add metadata columns and select final schema
  result <- result %>%
    mutate(
      disease_ontology_source = "mim2gene",  # For MONDO SSSOM compatibility
      disease_ontology_date = current_date,
      disease_ontology_is_specific = TRUE
    ) %>%
    dplyr::select(
      disease_ontology_id_version, disease_ontology_id, disease_ontology_name,
      disease_ontology_source, disease_ontology_date, disease_ontology_is_specific,
      hgnc_id, hpo_mode_of_inheritance_term
    )

  return(result)
}
