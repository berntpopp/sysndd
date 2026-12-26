# functions/hgnc-store.R
#
# Replacing the HGNC gene table and the symbol lookup derived from it.
#
# Saving an entity takes a shared lock on its gene, so a curator waits as long as
# the replacement holds the gene table. All slow work (parsing, sending 45,000
# wide rows) therefore goes into temporary staging tables first; the transaction
# only copies them over.

#' Lookup rows for a set of genes
#'
#' Every current, previous and alias symbol becomes one upper-case row.
#'
#' @param genes Data frame with hgnc_id, symbol, prev_symbol and alias_symbol
#'   (several symbols separated by "|"); missing columns count as empty.
#' @return Data frame: lookup_symbol, hgnc_id, symbol_type.
hgnc_symbol_lookup_rows <- function(genes) {
  symbols_of <- function(column, type) {
    values <- as.character(genes[[column]] %||% rep(NA_character_, nrow(genes)))
    parts <- strsplit(values, "|", fixed = TRUE)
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
  unique(lookup[!is.na(lookup$lookup_symbol) & nzchar(lookup$lookup_symbol), ])
}

#' Fill a temporary copy of a table with new rows
#'
#' @return SQL column list to use when copying the staging table back.
#' @keywords internal
hgnc_stage_rows <- function(conn, table, staging, rows) {
  DBI::dbExecute(conn, sprintf("DROP TEMPORARY TABLE IF EXISTS %s", staging))
  DBI::dbExecute(conn, sprintf("CREATE TEMPORARY TABLE %s LIKE %s", staging, table))
  db_bulk_insert(conn, staging, rows)
  paste(as.character(DBI::dbQuoteIdentifier(conn, names(rows))), collapse = ", ")
}

#' Replace `non_alt_loci_set` and `hgnc_symbol_lookup` with a new HGNC release
#'
#' All or nothing: a release with implausibly few genes is refused, and an error
#' leaves the old tables in place. Two kinds of old data survive:
#' - genes that HGNC withdrew but an entity still refers to,
#' - coordinates (`bed_hg19`, `bed_hg38`) for which the new data has none,
#'   because an Ensembl outage yields NA for every gene.
#'
#' Both tables change together, because the comparisons import resolves gene
#' symbols only through the lookup.
#'
#' @param conn DBI connection without an open transaction.
#' @param hgnc_data Data frame; columns unknown to the table are ignored.
#' @return List: rows_processed, columns_written, columns_dropped, genes_retained,
#'   coordinates_kept, lookup_symbols, locked_seconds.
hgnc_replace_gene_table <- function(conn, hgnc_data) {
  db_cols <- DBI::dbListFields(conn, "non_alt_loci_set")
  columns <- intersect(names(hgnc_data), db_cols)
  dropped <- setdiff(names(hgnc_data), db_cols)
  message(sprintf(
    "[HGNC update] Columns without a target (dropped): %s; columns without a source (NULL): %s",
    paste(dropped, collapse = ", "), paste(setdiff(db_cols, columns), collapse = ", ")
  ))
  new_genes <- as.data.frame(hgnc_data)[columns]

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

  lookup <- hgnc_symbol_lookup_rows(new_genes)
  on.exit(try(DBI::dbExecute(
    conn, "DROP TEMPORARY TABLE IF EXISTS hgnc_staged_genes, hgnc_staged_lookup"
  ), silent = TRUE), add = TRUE)
  gene_columns <- hgnc_stage_rows(conn, "non_alt_loci_set", "hgnc_staged_genes", new_genes)
  lookup_columns <- hgnc_stage_rows(conn, "hgnc_symbol_lookup", "hgnc_staged_lookup", lookup)

  # Replacing the parent of ndd_entity.hgnc_id row by row is only possible with
  # the checks off; the retained genes below keep every reference valid.
  DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 0")
  on.exit(try(DBI::dbExecute(conn, "SET FOREIGN_KEY_CHECKS = 1"), silent = TRUE), add = TRUE)

  locked_at <- NULL
  retained <- DBI::dbWithTransaction(conn, {
    # The lookup first: nobody waits for it, but everybody for the genes.
    DBI::dbExecute(conn, "DELETE FROM hgnc_symbol_lookup")
    DBI::dbExecute(conn, sprintf(
      "INSERT INTO hgnc_symbol_lookup (%s) SELECT %s FROM hgnc_staged_lookup", lookup_columns, lookup_columns
    ))

    locked_at <- proc.time()[["elapsed"]]
    # Locks the genes before the entities are read: an entity saved meanwhile
    # is either seen here or waits until the new genes are in place.
    withdrawn <- DBI::dbGetQuery(
      conn,
      "SELECT g.* FROM non_alt_loci_set g
       LEFT JOIN hgnc_staged_genes s ON s.hgnc_id = g.hgnc_id
       WHERE s.hgnc_id IS NULL FOR UPDATE"
    )
    referenced <- if (nrow(withdrawn) > 0) {
      DBI::dbGetQuery(
        conn,
        sprintf(
          "SELECT DISTINCT hgnc_id FROM ndd_entity WHERE hgnc_id IN (%s) FOR SHARE",
          paste(rep("?", nrow(withdrawn)), collapse = ", ")
        ),
        params = unname(as.list(withdrawn$hgnc_id))
      )$hgnc_id
    }
    kept_genes <- withdrawn[withdrawn$hgnc_id %in% referenced, , drop = FALSE]

    DBI::dbExecute(conn, "DELETE FROM non_alt_loci_set")
    DBI::dbExecute(conn, sprintf(
      "INSERT INTO non_alt_loci_set (%s) SELECT %s FROM hgnc_staged_genes", gene_columns, gene_columns
    ))
    db_bulk_insert(conn, "non_alt_loci_set", kept_genes)
    db_bulk_insert(conn, "hgnc_symbol_lookup", hgnc_symbol_lookup_rows(kept_genes))
    kept_genes
  })
  locked_seconds <- round(proc.time()[["elapsed"]] - locked_at, 1)
  message(sprintf("[HGNC update] Gene table was locked for %.1f s", locked_seconds))
  if (nrow(retained) > 0) {
    message(sprintf(
      "[HGNC update] Kept %d genes that are no longer in HGNC but have entities: %s",
      nrow(retained), paste(retained$hgnc_id, collapse = ", ")
    ))
  }

  list(
    rows_processed = nrow(new_genes),
    columns_written = ncol(new_genes),
    columns_dropped = length(dropped),
    genes_retained = nrow(retained),
    coordinates_kept = as.integer(coordinates_kept),
    lookup_symbols = nrow(lookup) + nrow(hgnc_symbol_lookup_rows(retained)),
    locked_seconds = locked_seconds
  )
}
