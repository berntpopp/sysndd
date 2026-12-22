# functions/hgnc-store.R
#
# Replacing the HGNC gene table and the symbol lookup derived from it.

#' Rebuild `hgnc_symbol_lookup` from `non_alt_loci_set`
#'
#' Every current, previous and alias symbol becomes one upper-case row. Run it in
#' the transaction that changes `non_alt_loci_set`: the comparisons import
#' resolves gene symbols only through this table.
#'
#' @param conn DBI connection (caller owns the transaction).
#' @return Number of rows written.
hgnc_rebuild_symbol_lookup <- function(conn) {
  genes <- DBI::dbGetQuery(
    conn, "SELECT hgnc_id, symbol, prev_symbol, alias_symbol FROM non_alt_loci_set"
  )
  symbols_of <- function(column, type) {
    parts <- strsplit(as.character(genes[[column]]), "|", fixed = TRUE)
    data.frame(
      lookup_symbol = toupper(trimws(as.character(unlist(parts)))),
      hgnc_id = rep(as.character(genes$hgnc_id), lengths(parts)),
      symbol_type = rep(type, sum(lengths(parts))),
      stringsAsFactors = FALSE
    )
  }
  lookup <- rbind(
    symbols_of("symbol", "current"),
    symbols_of("prev_symbol", "previous"),
    symbols_of("alias_symbol", "alias")
  )
  lookup <- unique(lookup[!is.na(lookup$lookup_symbol) & nzchar(lookup$lookup_symbol), ])

  DBI::dbExecute(conn, "DELETE FROM hgnc_symbol_lookup")
  db_bulk_insert(conn, "hgnc_symbol_lookup", lookup, chunk_size = 2000L)
}

#' Replace `non_alt_loci_set` with a new HGNC release
#'
#' All or nothing: a release with implausibly few genes is refused, and an error
#' leaves the old table and lookup in place. Two kinds of old data survive:
#' - genes that HGNC withdrew but an entity still refers to,
#' - coordinates (`bed_hg19`, `bed_hg38`) for which the new data has none,
#'   because an Ensembl outage yields NA for every gene.
#'
#' @param conn DBI connection without an open transaction.
#' @param hgnc_data Data frame; columns unknown to the table are ignored.
#' @return List: rows_processed, columns_written, columns_dropped, genes_retained,
#'   coordinates_kept, lookup_symbols.
hgnc_replace_gene_table <- function(conn, hgnc_data) {
  db_cols <- DBI::dbListFields(conn, "non_alt_loci_set")
  columns <- intersect(names(hgnc_data), db_cols)
  dropped <- setdiff(names(hgnc_data), db_cols)
  message(sprintf(
    "[HGNC update] Columns without a target (dropped): %s; columns without a source (NULL): %s",
    paste(dropped, collapse = ", "), paste(setdiff(db_cols, columns), collapse = ", ")
  ))
  new_genes <- as.data.frame(hgnc_data)[columns]

  # Replacing the parent of ndd_entity.hgnc_id row by row is only possible with
  # the checks off; the retained genes below keep every reference valid.
  DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 0")
  on.exit(try(DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 1"), silent = TRUE), add = TRUE)

  DBI::dbWithTransaction(conn, {
    old_genes <- DBI::dbGetQuery(conn, "SELECT hgnc_id, bed_hg19, bed_hg38 FROM non_alt_loci_set")
    import_require_rows("hgnc", nrow(new_genes), nrow(old_genes))

    coordinates_kept <- 0L
    for (column in c("bed_hg19", "bed_hg38")) {
      new_values <- as.character(new_genes[[column]] %||% rep(NA_character_, nrow(new_genes)))
      old_values <- as.character(old_genes[[column]])[match(new_genes$hgnc_id, old_genes$hgnc_id)]
      keep <- is.na(new_values) & !is.na(old_values)
      coordinates_kept <- coordinates_kept + sum(keep)
      new_genes[[column]] <- ifelse(keep, old_values, new_values)
    }

    referenced <- DBI::dbGetQuery(
      conn,
      "SELECT * FROM non_alt_loci_set
       WHERE hgnc_id IN (SELECT hgnc_id FROM ndd_entity WHERE hgnc_id IS NOT NULL)"
    )
    retained <- referenced[!referenced$hgnc_id %in% new_genes$hgnc_id, , drop = FALSE]
    if (nrow(retained) > 0) {
      message(sprintf(
        "[HGNC update] Kept %d genes that are no longer in HGNC but have entities: %s",
        nrow(retained), paste(retained$hgnc_id, collapse = ", ")
      ))
    }

    DBI::dbExecute(conn, "DELETE FROM non_alt_loci_set")
    db_bulk_insert(conn, "non_alt_loci_set", new_genes)
    db_bulk_insert(conn, "non_alt_loci_set", retained)
    lookup_symbols <- hgnc_rebuild_symbol_lookup(conn)

    list(
      rows_processed = nrow(new_genes),
      columns_written = ncol(new_genes),
      columns_dropped = length(dropped),
      genes_retained = nrow(retained),
      coordinates_kept = as.integer(coordinates_kept),
      lookup_symbols = as.integer(lookup_symbols)
    )
  })
}
