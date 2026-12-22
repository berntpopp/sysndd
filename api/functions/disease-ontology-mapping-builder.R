# functions/disease-ontology-mapping-builder.R
# Disease cross-ontology mapping builder: SQL-driven derivation and DB write-path
# for the disease_ontology_mapping table and disease_ontology_set projection columns.
#
# Depends on: mondo-index-builder.R (for MONDO_TARGET_ALLOWLIST, mondo_merge_xrefs)

require(dplyr)
require(tibble)
require(DBI)

# ---------------------------------------------------------------------------
# Column map: which disease_ontology_set column each allowlist prefix writes to
# (OMIM is the disease_ontology_id anchor itself — no separate column needed)
# ---------------------------------------------------------------------------
.MAPPING_PREFIX_COLUMN <- c(
  DOID     = "DOID",
  MONDO    = "MONDO",
  Orphanet = "Orphanet",
  EFO      = "EFO",
  UMLS     = "UMLS",
  MedGen   = "MedGen",
  NCIT     = "NCIT",
  GARD     = "GARD"
)

# ---------------------------------------------------------------------------
# B6: Derive disease cross-ontology mappings
# ---------------------------------------------------------------------------

#' Derive disease cross-ontology mapping rows
#'
#' For each distinct disease_ontology_id in disease_ontology_set:
#' 1. Emits a sysndd_native mapping row (self-referencing, source = "sysndd_native").
#' 2. Resolves a MONDO hub: if the prefix is MONDO, uses it directly; otherwise
#'    looks up the strongest-predicate match among the xrefs.
#' 3. If a MONDO hub is found, emits a MONDO mapping row and all downstream
#'    cross-ontology mappings of the resolved hub.
#'
#' @param conn DBI connection.
#' @param target_allowlist Character vector of prefixes to include in output.
#'   Defaults to MONDO_TARGET_ALLOWLIST.
#' @param xrefs Cross-references as returned by mondo_merge_xrefs(); by default
#'   the stored `mondo_xref` rows. Passing them lets a rebuild derive the
#'   mappings before it opens its write transaction.
#' @param release_version MONDO release of `xrefs`.
#' @return Tibble with columns: disease_ontology_id, mondo_id, target_prefix,
#'   target_id, target_label, predicate, source, release_version.
#' @export
disease_mapping_derive <- function(conn, target_allowlist = MONDO_TARGET_ALLOWLIST,
                                   xrefs = NULL, release_version = NA_character_) {
  disease_ids <- DBI::dbGetQuery(
    conn,
    "SELECT DISTINCT disease_ontology_id FROM disease_ontology_set"
  )$disease_ontology_id
  disease_ids <- as.character(disease_ids)

  if (is.null(xrefs)) {
    xrefs <- DBI::dbGetQuery(
      conn,
      paste0(
        "SELECT mondo_id, target_prefix, target_id, target_label, predicate, origin, release_version ",
        "FROM mondo_xref"
      )
    )
    release_version <- as.character(xrefs$release_version[!is.na(xrefs$release_version)])[1]
  }
  xrefs$source <- c("mondo_obo_xref", "mondo_sssom")[(xrefs$origin %in% "sssom") + 1L]
  xrefs$prank <- mondo_predicate_rank(xrefs$predicate)

  native <- tibble::tibble(
    disease_ontology_id = disease_ids,
    mondo_id            = NA_character_,
    target_prefix       = mondo_curie_prefix(disease_ids),
    target_id           = disease_ids,
    target_label        = NA_character_,
    predicate           = NA_character_,
    source              = "sysndd_native"
  )

  # The hub is the MONDO term with the strongest predicate for this id. A MONDO
  # id is its own hub.
  by_strength <- order(xrefs$prank)
  anchor_row <- by_strength[match(toupper(disease_ids), toupper(xrefs$target_id)[by_strength])]
  is_mondo <- native$target_prefix %in% "MONDO"
  hub <- as.character(xrefs$mondo_id)[anchor_row]
  hub[is_mondo] <- disease_ids[is_mondo]

  via_xref <- which(!is_mondo & !is.na(native$target_prefix) & !is.na(hub))
  mondo_rows <- tibble::tibble(
    disease_ontology_id = disease_ids[via_xref],
    mondo_id            = hub[via_xref],
    target_prefix       = "MONDO",
    target_id           = hub[via_xref],
    target_label        = NA_character_,
    predicate           = as.character(xrefs$predicate)[anchor_row[via_xref]],
    source              = xrefs$source[anchor_row[via_xref]]
  )

  # All other ids of the hub, once per (prefix, id), strongest predicate first.
  # The disease's own id and MONDO are covered by the rows above.
  downstream <- xrefs[by_strength, , drop = FALSE]
  downstream <- downstream[
    downstream$target_prefix %in% target_allowlist & downstream$target_prefix != "MONDO", ,
    drop = FALSE
  ]
  downstream <- downstream[
    !duplicated(downstream[c("mondo_id", "target_prefix", "target_id")]), ,
    drop = FALSE
  ]
  rows_of_hub <- split(seq_len(nrow(downstream)), downstream$mondo_id)[hub]
  row <- as.integer(unlist(rows_of_hub, use.names = FALSE))
  disease <- rep(disease_ids, lengths(rows_of_hub))
  other <- which(downstream$target_id[row] != disease)
  row <- row[other]
  downstream_rows <- tibble::tibble(
    disease_ontology_id = disease[other],
    mondo_id            = as.character(downstream$mondo_id)[row],
    target_prefix       = as.character(downstream$target_prefix)[row],
    target_id           = as.character(downstream$target_id)[row],
    target_label        = as.character(downstream$target_label)[row],
    predicate           = as.character(downstream$predicate)[row],
    source              = as.character(downstream$source)[row]
  )

  result <- dplyr::bind_rows(native, mondo_rows, downstream_rows)
  result$release_version <- rep(as.character(release_version), nrow(result))
  result
}

# ---------------------------------------------------------------------------
# B6: Write mappings to DB + refresh projection columns
# ---------------------------------------------------------------------------

#' Write derived disease_ontology_mapping rows to the DB and refresh projections
#'
#' Must be called inside the caller's transaction. Deletes existing rows first
#' (DELETE, never TRUNCATE — TRUNCATE auto-commits and breaks rollback).
#'
#' Also refreshes denormalized columns in disease_ontology_set:
#' UMLS, MedGen, NCIT, GARD, ontology_mapping_release — for each allowlist
#' prefix that has a corresponding column, joins disease_ontology_mapping and
#' updates disease_ontology_set using the best (highest-rank) mapping value.
#'
#' @param conn DBI connection (already in a transaction).
#' @param mapping_tbl Tibble from disease_mapping_derive().
#' @param release_version Character release version string.
#' @return Invisibly NULL.
#' @export
disease_mapping_write <- function(conn, mapping_tbl, release_version) {
  # Delete existing rows (NOT TRUNCATE — must be rollback-safe)
  DBI::dbExecute(conn, "DELETE FROM disease_ontology_mapping")

  if (nrow(mapping_tbl) == 0L) return(invisible(NULL))

  # Ensure is_active column is set
  mapping_tbl$is_active <- 1L

  # Batch insert
  batch_size <- 5000L
  starts     <- seq(1L, nrow(mapping_tbl), by = batch_size)
  for (s in starts) {
    e    <- min(s + batch_size - 1L, nrow(mapping_tbl))
    rows <- mapping_tbl[s:e, ]
    DBI::dbAppendTable(conn, "disease_ontology_mapping", rows)
  }

  # Refresh projection columns in disease_ontology_set where columns exist
  dos_cols <- tryCatch(
    names(DBI::dbGetQuery(conn, "SELECT * FROM disease_ontology_set LIMIT 0")),
    error = function(e) character(0L)
  )

  # C2: Reset all 8 projection columns to NULL first so stale values don't persist
  # for diseases that lost a prefix's mappings in this refresh.
  reset_parts <- vapply(names(.MAPPING_PREFIX_COLUMN), function(prefix) {
    col <- .MAPPING_PREFIX_COLUMN[[prefix]]
    if (col %in% dos_cols) paste0("`", col, "` = NULL") else ""
  }, character(1L))
  reset_parts <- reset_parts[nzchar(reset_parts)]
  if (length(reset_parts) > 0L) {
    # An error must reach the caller's transaction: a deadlock has already rolled
    # it back, and carrying on would commit only the statements after it.
    DBI::dbExecute(
      conn,
      paste0("UPDATE disease_ontology_set SET ", paste(reset_parts, collapse = ", "))
    )
  }

  # C2: Populate each column using GROUP_CONCAT(DISTINCT ... ORDER BY ... SEPARATOR ';')
  # so values are semicolon-joined and deterministic, matching the varchar(200) convention.
  for (prefix in names(.MAPPING_PREFIX_COLUMN)) {
    col <- .MAPPING_PREFIX_COLUMN[[prefix]]
    if (!(col %in% dos_cols)) next

    # I3: Use parameterized query for the prefix value to avoid SQL injection.
    # The column name is from our own trusted constant map so backtick-quoting is safe.
    sql <- paste0(
      "UPDATE disease_ontology_set dos ",
      "JOIN (",
      "  SELECT d.disease_ontology_id, ",
      "    LEFT(GROUP_CONCAT(DISTINCT d.target_id ORDER BY d.target_id SEPARATOR ';'), 200) AS joined_ids ",
      "  FROM disease_ontology_mapping d ",
      "  WHERE d.target_prefix = ? ",
      "    AND d.source != 'sysndd_native' ",
      "    AND d.is_active = 1 ",
      "    AND d.target_id IS NOT NULL ",
      "  GROUP BY d.disease_ontology_id ",
      ") best ON dos.disease_ontology_id = best.disease_ontology_id ",
      "SET dos.`", col, "` = best.joined_ids"
    )
    DBI::dbExecute(conn, sql, params = unname(list(prefix)))
  }

  # I3: Update ontology_mapping_release using a parameterized query.
  if ("ontology_mapping_release" %in% dos_cols && !is.na(release_version)) {
    DBI::dbExecute(
      conn,
      paste0(
        "UPDATE disease_ontology_set ",
        "SET ontology_mapping_release = ? ",
        "WHERE disease_ontology_id IN (",
        "  SELECT DISTINCT disease_ontology_id FROM disease_ontology_mapping",
        ")"
      ),
      params = unname(list(release_version))
    )
  }

  invisible(NULL)
}
