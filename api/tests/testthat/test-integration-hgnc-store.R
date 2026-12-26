# test-integration-hgnc-store.R
#
# hgnc_replace_gene_table() against real MySQL.
#
# The function owns its transaction, so these tests cannot run inside
# with_test_db_transaction(). They work on private copies of the two tables:
# TEMPORARY tables of the same name shadow the real ones for this connection.

library(testthat)

for (file in c("db-helpers", "db-bulk-insert", "import-guards", "hgnc-store")) {
  source_api_file(paste0("functions/", file, ".R"), local = FALSE)
}

local_hgnc_tables <- function(genes, entity_genes = character(), .frame = parent.frame()) {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(conn), envir = .frame)
  if (!DBI::dbExistsTable(conn, "hgnc_symbol_lookup")) skip("HGNC tables not present")
  for (table in c("non_alt_loci_set", "hgnc_symbol_lookup")) {
    DBI::dbExecute(conn, sprintf("CREATE TEMPORARY TABLE copy_of LIKE %s", table))
    DBI::dbExecute(conn, sprintf("ALTER TABLE copy_of RENAME TO %s", table))
  }
  DBI::dbExecute(conn, "CREATE TEMPORARY TABLE ndd_entity (hgnc_id VARCHAR(10) CHARACTER SET utf8mb3)")
  db_bulk_insert(conn, "ndd_entity", data.frame(hgnc_id = entity_genes))
  db_bulk_insert(conn, "non_alt_loci_set", genes)
  conn
}
gene <- function(id, symbol, prev = NA, alias = NA, hg19 = NA, hg38 = NA) {
  data.frame(
    hgnc_id = paste0("HGNC:", id), symbol = symbol, prev_symbol = as.character(prev),
    alias_symbol = as.character(alias), bed_hg19 = as.character(hg19), bed_hg38 = as.character(hg38)
  )
}
lookup <- function(conn, symbol) {
  DBI::dbGetQuery(conn, "SELECT hgnc_id, symbol_type FROM hgnc_symbol_lookup WHERE lookup_symbol = ?",
                  params = list(symbol))
}

test_that("a new release rebuilds the symbol lookup with it", {
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "1")
  conn <- local_hgnc_tables(gene(1, "OLDNAME"))
  db_bulk_insert(conn, "hgnc_symbol_lookup", hgnc_symbol_lookup_rows(DBI::dbReadTable(conn, "non_alt_loci_set")))

  result <- hgnc_replace_gene_table(conn, rbind(
    gene(1, "NEWNAME", prev = "OLDNAME|Older name", alias = "ali1| ali2"),
    gene(2, "OTHER")
  ))
  expect_equal(result$rows_processed, 2L)
  expect_equal(result$lookup_symbols, 6L)
  expect_equal(lookup(conn, "NEWNAME")$symbol_type, "current")
  expect_equal(lookup(conn, "OLDNAME"), data.frame(hgnc_id = "HGNC:1", symbol_type = "previous"))
  expect_equal(lookup(conn, "OLDER NAME")$hgnc_id, "HGNC:1")
  expect_equal(lookup(conn, "ALI2")$symbol_type, "alias")
})

test_that("coordinates survive an Ensembl outage and are replaced when available", {
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "1")
  conn <- local_hgnc_tables(rbind(
    gene(1, "A", hg19 = "chr1:1-2", hg38 = "chr1:3-4"), gene(2, "B", hg19 = "chr2:1-2")
  ))
  result <- hgnc_replace_gene_table(conn, rbind(gene(1, "A", hg19 = "chr1:5-6"), gene(2, "B"), gene(3, "C")))
  expect_equal(result$coordinates_kept, 2L)
  stored <- DBI::dbGetQuery(conn, "SELECT bed_hg19, bed_hg38 FROM non_alt_loci_set ORDER BY hgnc_id")
  expect_equal(stored$bed_hg19, c("chr1:5-6", "chr2:1-2", NA))
  expect_equal(stored$bed_hg38, c("chr1:3-4", NA, NA))
})

test_that("a withdrawn gene stays while an entity refers to it", {
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "1")
  conn <- local_hgnc_tables(rbind(gene(1, "A"), gene(2, "B"), gene(3, "C")), entity_genes = "HGNC:2")
  result <- hgnc_replace_gene_table(conn, gene(1, "A"))
  expect_equal(result$genes_retained, 1L)
  expect_equal(DBI::dbGetQuery(conn, "SELECT symbol FROM non_alt_loci_set ORDER BY symbol")$symbol, c("A", "B"))
  expect_equal(lookup(conn, "B")$hgnc_id, "HGNC:2")
  expect_equal(nrow(lookup(conn, "C")), 0)
})

test_that("rows are sent before the transaction that locks out curators", {
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "1")
  conn <- local_hgnc_tables(rbind(gene(1, "A"), gene(2, "B")), entity_genes = "HGNC:2")
  in_transaction <- FALSE
  with_transaction <- DBI::dbWithTransaction
  execute <- DBI::dbExecute
  sent <- c(before = 0, locked = 0)
  local_mocked_bindings(
    dbWithTransaction = function(conn, code) {
      in_transaction <<- TRUE
      on.exit(in_transaction <<- FALSE)
      with_transaction(conn, code)
    },
    dbExecute = function(conn, statement, params = NULL, ...) {
      if (startsWith(statement, "INSERT") && !is.null(params)) {
        where <- if (in_transaction) "locked" else "before"
        sent[[where]] <<- sent[[where]] + length(params[[1]])
      }
      execute(conn, statement, params = params, ...)
    },
    .package = "DBI"
  )
  hgnc_replace_gene_table(conn, gene(11:60, paste0("G", 11:60)))
  # 50 genes and their symbols; only the retained gene is sent under the lock.
  expect_equal(sent, c(before = 100, locked = 2))
})

test_that("a short release or a write error changes nothing", {
  conn <- local_hgnc_tables(rbind(gene(1, "A"), gene(2, "B")))
  db_bulk_insert(conn, "hgnc_symbol_lookup", hgnc_symbol_lookup_rows(DBI::dbReadTable(conn, "non_alt_loci_set")))
  genes <- function() DBI::dbGetQuery(conn, "SELECT symbol FROM non_alt_loci_set ORDER BY symbol")$symbol

  expect_error(hgnc_replace_gene_table(conn, gene(1, "A")[0, ]), "Nothing was replaced")
  expect_error(hgnc_replace_gene_table(conn, gene(1, "A")), "Nothing was replaced")
  withr::local_envvar(IMPORT_MIN_ROWS_HGNC = "1")
  expect_error(hgnc_replace_gene_table(conn, gene(1, strrep("X", 5000))))
  expect_equal(genes(), c("A", "B"))
  expect_equal(lookup(conn, "B")$hgnc_id, "HGNC:2")
  expect_equal(DBI::dbGetQuery(conn, "SELECT @@SESSION.foreign_key_checks AS on_")$on_, 1)
})
