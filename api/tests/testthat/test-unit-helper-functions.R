# tests/testthat/test-unit-helper-functions.R
# Unit tests for api/functions/helper-functions.R
#
# These tests cover pure functions that don't require database access.
# Run with: Rscript -e "testthat::test_file('tests/testthat/test-unit-helper-functions.R')"

# Load required libraries
library(testthat)
library(dplyr)
library(tibble)
library(stringr)
library(tidyr)

# Source the functions being tested using the helper
# Use local = FALSE to make functions available in test scope
source_api_file("functions/helper-functions.R", local = FALSE)
# errors.R provides stop_for_bad_request(), which select_tibble_fields() uses to
# signal a recoverable 400. Source into the global env so select_tibble_fields()
# (also global) resolves the LOCAL stop_for_bad_request() rather than the
# httpproblems package export — this mirrors the production bootstrap
# (load_modules.R sources into .GlobalEnv).
source_api_file("core/errors.R", local = FALSE, envir = globalenv())

# =============================================================================
# is_valid_email() tests
# =============================================================================

test_that("is_valid_email returns TRUE for valid email addresses", {
  expect_true(is_valid_email("test@example.com"))
  expect_true(is_valid_email("user.name@domain.org"))
  expect_true(is_valid_email("user+tag@example.co.uk"))
  expect_true(is_valid_email("USER@CAPS.COM"))
  expect_true(is_valid_email("john.doe123@university.edu"))
})

test_that("is_valid_email returns FALSE for invalid email addresses", {
  expect_false(is_valid_email("not-an-email"))
  expect_false(is_valid_email("missing@"))
  expect_false(is_valid_email("@nodomain.com"))
  expect_false(is_valid_email(""))
  expect_false(is_valid_email("no-at-sign.com"))
})

test_that("is_valid_email handles edge cases", {
  # Single character domain parts should fail (needs 2+ chars in TLD)
  expect_false(is_valid_email("test@example.c"))

  # Numbers in email are valid
  expect_true(is_valid_email("user123@domain456.com"))

  # Dots in local part are valid
  expect_true(is_valid_email("first.last@example.com"))

  # Underscores are valid
  expect_true(is_valid_email("user_name@example.com"))
})


# =============================================================================
# generate_initials() tests
# =============================================================================

test_that("generate_initials creates correct initials from names", {
  expect_equal(generate_initials("John", "Doe"), "JD")
  expect_equal(generate_initials("Ada", "Lovelace"), "AL")
  expect_equal(generate_initials("Marie", "Curie"), "MC")
})

test_that("generate_initials handles single-letter names", {
  expect_equal(generate_initials("A", "B"), "AB")
})

test_that("generate_initials handles lowercase input", {
  # Function takes first char regardless of case
  expect_equal(generate_initials("john", "doe"), "jd")
})


# =============================================================================
# generate_sort_expressions() tests
# =============================================================================

test_that("generate_sort_expressions parses ascending sort", {
  result <- generate_sort_expressions("+name", unique_id = "id")

  expect_true("name" %in% result)
  # unique_id should be appended if not present
  expect_true("id" %in% result)
})

test_that("generate_sort_expressions parses descending sort", {
  result <- generate_sort_expressions("-name", unique_id = "id")

  expect_true("desc(name)" %in% result)
  expect_true("id" %in% result)
})

test_that("generate_sort_expressions handles multiple columns", {
  result <- generate_sort_expressions("+name,-age,+date", unique_id = "id")

  expect_true("name" %in% result)
  expect_true("desc(age)" %in% result)
  expect_true("date" %in% result)
  expect_true("id" %in% result)
})

test_that("generate_sort_expressions defaults to ascending without prefix", {

  result <- generate_sort_expressions("name", unique_id = "id")

  expect_true("name" %in% result)
})

test_that("generate_sort_expressions includes unique_id only once", {
  # When unique_id is already in sort list, don't duplicate
  result <- generate_sort_expressions("+entity_id,-name", unique_id = "entity_id")

  # entity_id should appear only once
  expect_equal(sum(grepl("entity_id", result)), 1)
})


# =============================================================================
# generate_filter_expressions() tests
# =============================================================================

test_that("generate_filter_expressions returns empty string for empty input", {
  expect_equal(generate_filter_expressions(""), "")
})

test_that("generate_filter_expressions returns empty string for 'null' input", {
  expect_equal(generate_filter_expressions("null"), "")
})

# The generated source calls the predicates of filter-apply.R. What a filter
# matches is tested in test-unit-filter-engine.R; these tests pin the shape.

test_that("generate_filter_expressions handles contains operation", {
  expect_equal(generate_filter_expressions("contains(name,'John')"), "filter_text_any(name, 'John')")
  expect_equal(
    generate_filter_expressions("contains(any,John)"),
    "if_any(everything(), ~ filter_text_any(.x, 'John'))"
  )
  expect_equal(
    generate_filter_expressions("contains(all,John)"),
    "if_all(everything(), ~ filter_text_any(.x, 'John'))"
  )
})

test_that("generate_filter_expressions handles equals operation (single column)", {
  expect_equal(generate_filter_expressions("equals(status,'active')"), "filter_text_equals(status, 'active')")
})

test_that("equals with an identifier reaches MySQL as a plain comparison that can use an index", {
  # test-integration-filter-paths.R runs the pushdown.
  for (filter in c("equals(symbol,GRIN2B)", "and(equals(symbol,GRIN2B),equals(category,Definitive))")) {
    sql <- filter_expression_for_sql(rlang::parse_expr(generate_filter_expressions(filter)))
    sql <- paste(rlang::expr_deparse(sql), collapse = " ")
    expect_match(sql, '(symbol == "GRIN2B")', fixed = TRUE)
    expect_no_match(sql, "LENGTH(symbol)", fixed = TRUE)
  }
})

test_that("generate_filter_expressions handles equals over any/all columns", {
  expect_equal(
    generate_filter_expressions("equals(any,'active')"),
    "if_any(everything(), ~ filter_text_equals(.x, 'active'))"
  )
  expect_equal(
    generate_filter_expressions("equals(all,'active')"),
    "if_all(everything(), ~ filter_text_equals(.x, 'active'))"
  )
})

test_that("generate_filter_expressions keeps values with regex characters as they are", {
  for (val in c("GR.IN2B", "AB[CD]", "ABC|XYZ", "P53*", "AB+CD")) {
    expect_equal(
      generate_filter_expressions(sprintf("equals(symbol,'%s')", val)),
      sprintf("filter_text_equals(symbol, '%s')", val)
    )
  }
})

test_that("generate_filter_expressions composes clauses inside and()/or()", {
  expect_equal(
    generate_filter_expressions("and(equals(symbol,'GRIN2B'),equals(category,'Definitive'))"),
    "(filter_text_equals(symbol, 'GRIN2B') & filter_text_equals(category, 'Definitive'))"
  )
  expect_equal(
    generate_filter_expressions("or(equals(symbol,'GRIN2B'),equals(symbol,'MECP2'))"),
    "(filter_text_equals(symbol, 'GRIN2B') | filter_text_equals(symbol, 'MECP2'))"
  )
})

test_that("generate_filter_expressions parses the URL-encoded equals form GeneView/EntityView use", {
  expect_equal(generate_filter_expressions("equals(symbol%2CGRIN2B)"), "filter_text_equals(symbol, 'GRIN2B')")
  expect_equal(generate_filter_expressions("equals(hgnc_id,'HGNC:4586')"), "filter_text_equals(hgnc_id, 'HGNC:4586')")
})

test_that("generate_filter_expressions equals accepts an empty value", {
  expect_equal(generate_filter_expressions("equals(symbol,)"), "filter_text_equals(symbol, '')")
})

test_that("generate_filter_expressions keeps a quote that belongs to the value", {
  result <- generate_filter_expressions("equals(name,'O'Reilly')")
  expect_equal(rlang::parse_expr(result)[[3]], "O'Reilly")
})

test_that("generate_filter_expressions handles any operation with multiple values", {
  expected <- "filter_text_any(category, c('A', 'B', 'C'))"
  expect_equal(generate_filter_expressions("any(category,A,B,C)"), expected)
  expect_equal(generate_filter_expressions("any(category,'A','B','C')"), expected)
  # Quotes around the list make it one value that contains commas.
  expect_equal(generate_filter_expressions("any(category,'A,B,C')"), "filter_text_any(category, 'A,B,C')")
})

test_that("generate_filter_expressions handles 'and' logical operator", {
  result <- generate_filter_expressions("and(contains(name,'John'),equals(status,'active'))")
  expect_true(grepl("&", result))  # and uses &
})

test_that("generate_filter_expressions handles 'or' logical operator", {
  result <- generate_filter_expressions("or(contains(name,'John'),equals(status,'active'))")
  expect_true(grepl("\\|", result))  # or uses |
})

test_that("generate_filter_expressions throws error for unsupported operations", {
  expect_error(
    generate_filter_expressions("contains(name,'John')", operations_allowed = "fakeop"),
    "not supported"
  )
})

test_that("generate_filter_expressions handles greaterThan with numeric values", {
  # filter_range() converts the value to the type of the column.
  expect_equal(generate_filter_expressions("greaterThan(score,'0.5')"), "filter_range(score, '>', '0.5')")
})

test_that("generate_filter_expressions handles lessThan with numeric values", {
  result <- generate_filter_expressions("lessThan(count,'100')")

  expect_true(grepl("count", result))
  expect_true(grepl("<", result))
  expect_true(grepl("100", result))
})

test_that("generate_filter_expressions handles greaterThanOrEqual with numeric values", {
  # Note: Operation name is "greaterThanOrEqual" not "greaterThanOrEquals"
  result <- generate_filter_expressions("greaterThanOrEqual(value,'10')")

  expect_true(grepl("value", result))
  expect_true(grepl(">=", result))
  expect_true(grepl("10", result))
})

test_that("generate_filter_expressions handles lessThanOrEqual with numeric values", {
  # Note: Operation name is "lessThanOrEqual" not "lessThanOrEquals"
  result <- generate_filter_expressions("lessThanOrEqual(rank,'50')")

  expect_true(grepl("rank", result))
  expect_true(grepl("<=", result))
  expect_true(grepl("50", result))
})

test_that("generate_filter_expressions handles combined numeric filters", {
  # Test that multiple numeric filters work together (vectorized context)
  result <- generate_filter_expressions("and(greaterThan(score,'0.3'),lessThan(score,'0.9'))")

  expect_true(grepl("score", result))
  expect_true(grepl("&", result))  # and uses &
  expect_true(grepl(">", result))
  expect_true(grepl("<", result))
  expect_true(grepl("0\\.3", result))
  expect_true(grepl("0\\.9", result))
})


# =============================================================================
# select_tibble_fields() tests
# =============================================================================

test_that("select_tibble_fields selects specific columns", {
  test_data <- tibble(
    entity_id = 1:5,
    name = letters[1:5],
    age = 20:24,
    city = c("NYC", "LA", "SF", "CHI", "BOS")
  )

  result <- select_tibble_fields(test_data, "name,age", unique_id = "entity_id")

  expect_equal(ncol(result), 3)  # entity_id + name + age
  expect_true("entity_id" %in% colnames(result))
  expect_true("name" %in% colnames(result))
  expect_true("age" %in% colnames(result))
  expect_false("city" %in% colnames(result))
})

test_that("select_tibble_fields returns all columns when fields_requested is empty", {
  test_data <- tibble(
    entity_id = 1:3,
    name = letters[1:3],
    value = 10:12
  )

  result <- select_tibble_fields(test_data, "", unique_id = "entity_id")

  expect_equal(ncol(result), 3)
  expect_equal(colnames(result), colnames(test_data))
})

test_that("select_tibble_fields always includes unique_id even if not requested", {
  test_data <- tibble(
    entity_id = 1:3,
    name = letters[1:3],
    value = 10:12
  )

  result <- select_tibble_fields(test_data, "name", unique_id = "entity_id")

  expect_true("entity_id" %in% colnames(result))
  expect_true("name" %in% colnames(result))
})

test_that("select_tibble_fields throws error for non-existent columns", {
  test_data <- tibble(
    entity_id = 1:3,
    name = letters[1:3]
  )

  expect_error(
    select_tibble_fields(test_data, "nonexistent_column", unique_id = "entity_id"),
    "not in the column names"
  )
})

test_that("select_tibble_fields signals a 400 (not a 500) for unknown fields", {
  # Regression guard for the Modify Entity 500: a request for fields absent from
  # the queried view is a client error. The error must carry the error_400 class
  # so errorHandler maps it to HTTP 400 (mount_endpoints.R now routes every
  # endpoint sub-router through errorHandler), and must name the offending field.
  test_data <- tibble(entity_id = 1:3, name = letters[1:3])

  err <- tryCatch(
    select_tibble_fields(test_data, "is_active,replaced_by", unique_id = "entity_id"),
    error = function(e) e
  )

  expect_s3_class(err, "error_400")
  expect_equal(err$status, 400)
  expect_match(conditionMessage(err), "is_active")
  expect_match(conditionMessage(err), "replaced_by")
})


# =============================================================================
# generate_cursor_pag_inf() tests
# =============================================================================

test_that("generate_cursor_pag_inf returns all rows with page_size='all'", {
  test_data <- tibble(
    entity_id = 1:20,
    value = letters[1:20]
  )

  result <- generate_cursor_pag_inf(test_data, page_size = "all", pagination_identifier = "entity_id")

  expect_equal(nrow(result$data), 20)
  expect_equal(result$meta$perPage, 20)
  expect_equal(result$meta$totalItems, 20)
})

test_that("generate_cursor_pag_inf returns correct slice with numeric page_size", {
  test_data <- tibble(
    entity_id = 1:20,
    value = letters[1:20]
  )

  result <- generate_cursor_pag_inf(test_data, page_size = 5, page_after = 0, pagination_identifier = "entity_id")

  expect_equal(nrow(result$data), 5)
  expect_equal(result$meta$perPage, 5)
  expect_equal(result$meta$totalPages, 4)  # 20 / 5 = 4
})

test_that("generate_cursor_pag_inf meta contains expected fields", {
  test_data <- tibble(
    entity_id = 1:10,
    value = letters[1:10]
  )

  result <- generate_cursor_pag_inf(test_data, page_size = 3, pagination_identifier = "entity_id")

  expect_true("perPage" %in% names(result$meta))
  expect_true("currentPage" %in% names(result$meta))
  expect_true("totalPages" %in% names(result$meta))
  expect_true("totalItems" %in% names(result$meta))
})

test_that("generate_cursor_pag_inf links contain expected navigation links", {
  test_data <- tibble(
    entity_id = 1:10,
    value = letters[1:10]
  )

  result <- generate_cursor_pag_inf(test_data, page_size = 3, pagination_identifier = "entity_id")

  expect_true("prev" %in% names(result$links))
  expect_true("self" %in% names(result$links))
  expect_true("next" %in% names(result$links))
  expect_true("last" %in% names(result$links))
})

test_that("generate_cursor_pag_inf returns correct structure", {
  test_data <- tibble(
    entity_id = 1:5,
    value = letters[1:5]
  )

  result <- generate_cursor_pag_inf(test_data, page_size = 2, pagination_identifier = "entity_id")

  expect_true("links" %in% names(result))
  expect_true("meta" %in% names(result))
  expect_true("data" %in% names(result))
})

# -----------------------------------------------------------------------------
# Regression: the first-page cursor must not skip a row (#cursor-off-by-one).
#
# `nextItemID` on page 1 must be the LAST row actually shown on the page, so the
# client's subsequent `page_after=<id>` (strictly greater-than) filter resumes
# exactly after it. The historical bug set page-1 nextItemID to row
# (page_size + 1) — one row PAST the last shown row — so that row appeared on
# neither page 1 nor page 2 (verified live: VariO:0026 / HP:0002270 were lost).
# The corrected rule is unified across first and subsequent pages, and returns
# a null next cursor on the final page so an exact-multiple total does not
# produce a phantom trailing empty page.
# -----------------------------------------------------------------------------

test_that("generate_cursor_pag_inf page-1 nextItemID is the last shown row, not page_size + 1", {
  full <- tibble(
    entity_id = sprintf("row_%04d", seq_len(50)),
    value = seq_len(50)
  )

  res <- generate_cursor_pag_inf(
    full,
    page_size = 25,
    page_after = 0,
    pagination_identifier = "entity_id"
  )

  # Page 1 shows rows 1..25; the last shown row is row_0025.
  expect_equal(res$data$entity_id[[nrow(res$data)]], "row_0025")
  # The next cursor must point at that last shown row (was "row_0026").
  expect_identical(res$meta$nextItemID[[1]], "row_0025")
})

# Walk every page from page 1 following `nextItemID` until it is null, then
# assert the concatenation of all pages equals the full ordered id set exactly:
# no gaps, no duplicates, correct count, expected page count (no phantom extra
# page), a null final next cursor, and no empty page. Covered sizes: a
# non-divisor (25 over 123), an exact divisor (25 over 100), page_size == total
# (single full page), and page_size > total. Both a string cursor column
# (VariO/HP/PMID-style tables from #531) and the default numeric cursor column
# (entity_id, the majority of endpoints) are exercised: the page-1 sentinel
# page_after = 0 matches no row in either encoding (string ids never equal 0;
# numeric ids start at 1), so the first-page anchoring is covered for both.
cursor_pag_walk_cases <- list(
  list(n = 123L, ps = 25L, kind = "string"),
  list(n = 100L, ps = 25L, kind = "string"),
  list(n = 25L, ps = 25L, kind = "string"),
  list(n = 10L, ps = 25L, kind = "string"),
  list(n = 123L, ps = 25L, kind = "numeric"),
  list(n = 100L, ps = 25L, kind = "numeric")
)

for (.cursor_case in cursor_pag_walk_cases) {
  local({
    case <- .cursor_case
    test_that(sprintf(
      "generate_cursor_pag_inf walks every row exactly once (n=%d, page_size=%d, %s ids)",
      case$n, case$ps, case$kind
    ), {
      full <- tibble(
        entity_id = if (identical(case$kind, "numeric")) {
          seq_len(case$n)
        } else {
          sprintf("row_%04d", seq_len(case$n))
        },
        value = seq_len(case$n)
      )

      pages <- list()
      page_after <- 0
      repeat {
        res <- generate_cursor_pag_inf(
          full,
          page_size = case$ps,
          page_after = page_after,
          pagination_identifier = "entity_id"
        )
        pages[[length(pages) + 1L]] <- res
        nxt <- res$meta$nextItemID[[1]]
        if (identical(nxt, "null")) {
          break
        }
        page_after <- nxt
        if (length(pages) > case$n + 5L) {
          fail("pagination did not terminate (runaway next cursor)")
          break
        }
      }

      collected <- unlist(lapply(pages, function(p) p$data$entity_id))

      # Union of every page equals the full ordered id set: no gaps, no dupes.
      expect_equal(collected, full$entity_id)
      expect_equal(length(collected), case$n)
      expect_false(any(duplicated(collected)))

      # Exactly the expected number of pages (no phantom extra page) and the
      # final page terminates with a null next cursor.
      expect_equal(length(pages), ceiling(case$n / case$ps))
      expect_identical(pages[[length(pages)]]$meta$nextItemID[[1]], "null")

      # No empty page: a phantom next cursor would surface as a trailing page
      # with zero rows.
      expect_true(all(vapply(pages, function(p) nrow(p$data) > 0L, logical(1))))
    })
  })
}


# =============================================================================
# generate_tibble_fspec() tests
# =============================================================================

test_that("generate_tibble_fspec generates field specs from tibble", {
  test_data <- tibble(
    entity_id = 1:10,
    category = rep(c("A", "B"), 5),
    status = rep(c("active", "inactive"), 5)
  )

  result <- generate_tibble_fspec(test_data, "entity_id,category,status")

  expect_true("fspec" %in% names(result))
  expect_true("key" %in% names(result$fspec))
  expect_true("filterable" %in% names(result$fspec))
  expect_true("sortable" %in% names(result$fspec))
})

test_that("generate_tibble_fspec determines filterable/selectable based on unique values", {
  # Few unique values should be selectable
  # Threshold: >10 unique values -> filterable, <=2 -> selectable, 3-10 -> multi_selectable
  test_data <- tibble(
    entity_id = 1:15,
    binary = rep(c("yes", "no"), length.out = 15),
    multi = rep(c("A", "B", "C", "D"), length.out = 15),
    many = paste0("value", 1:15)  # 15 unique values -> >10 -> filterable
  )

  result <- generate_tibble_fspec(test_data, "binary,multi,many")

  binary_spec <- result$fspec %>% filter(key == "binary")
  multi_spec <- result$fspec %>% filter(key == "multi")
  many_spec <- result$fspec %>% filter(key == "many")

  # 2 unique values -> selectable
  expect_true(binary_spec$selectable)
  # 4 unique values -> multi_selectable
  expect_true(multi_spec$multi_selectable)
  # 15 unique values (>10) -> filterable
  expect_true(many_spec$filterable)
})

test_that("generate_tibble_fspec handles fspecInput filtering", {
  test_data <- tibble(
    entity_id = 1:5,
    col_a = letters[1:5],
    col_b = LETTERS[1:5],
    col_c = 1:5
  )

  result <- generate_tibble_fspec(test_data, "entity_id,col_a")

  # Only requested columns should be in output
  expect_equal(nrow(result$fspec), 2)
  expect_true("entity_id" %in% result$fspec$key)
  expect_true("col_a" %in% result$fspec$key)
  expect_false("col_b" %in% result$fspec$key)
})


# =============================================================================
# fspec_merge_filtered_counts() tests
# =============================================================================

test_that("fspec_merge_filtered_counts keeps global count and adds filtered count", {
  global <- generate_tibble_fspec(
    tibble(category = c("a", "b", "c"), symbol = c("X", "Y", "Z")),
    "category,symbol"
  )
  filtered <- generate_tibble_fspec(
    tibble(category = c("a", "b"), symbol = c("X", "Y")),
    "category,symbol"
  )

  merged <- fspec_merge_filtered_counts(global, filtered)

  # Total `count` is preserved from the global fspec...
  expect_equal(merged$fspec$count[merged$fspec$key == "category"], 3L)
  # ...while `count_filtered` reflects the filtered set.
  expect_equal(merged$fspec$count_filtered[merged$fspec$key == "category"], 2L)
  expect_true("count_filtered" %in% colnames(merged$fspec))
})

test_that("fspec_merge_filtered_counts joins by key, not by row position", {
  # Reverse the filtered fspec row order to prove the merge is key-based.
  global <- generate_tibble_fspec(
    tibble(alpha = c("a", "b", "c", "d"), zeta = c("p", "q", "r", "s")),
    "alpha,zeta"
  )
  filtered <- generate_tibble_fspec(
    tibble(alpha = "a", zeta = c("p", "q")),
    "zeta,alpha"
  )

  merged <- fspec_merge_filtered_counts(global, filtered)

  expect_equal(merged$fspec$count_filtered[merged$fspec$key == "alpha"], 1L)
  expect_equal(merged$fspec$count_filtered[merged$fspec$key == "zeta"], 2L)
})

test_that("fspec_merge_filtered_counts coalesces missing filtered keys to zero", {
  global <- generate_tibble_fspec(tibble(category = c("a", "b", "c")), "category")
  # Empty filtered set => no rows for any key.
  filtered <- generate_tibble_fspec(tibble(category = character(0)), "category")

  merged <- fspec_merge_filtered_counts(global, filtered)

  expect_equal(merged$fspec$count_filtered[merged$fspec$key == "category"], 0L)
})


# =============================================================================
# generate_panel_hash() and generate_json_hash() tests
# =============================================================================

test_that("generate_panel_hash produces consistent hash for same input", {
  genes <- c("HGNC:12345", "HGNC:67890")

  hash1 <- generate_panel_hash(genes)
  hash2 <- generate_panel_hash(genes)

  expect_equal(hash1, hash2)
})

test_that("generate_panel_hash produces different hash for different inputs", {
  genes1 <- c("HGNC:12345", "HGNC:67890")
  genes2 <- c("HGNC:12345", "HGNC:99999")

  hash1 <- generate_panel_hash(genes1)
  hash2 <- generate_panel_hash(genes2)

  expect_false(hash1 == hash2)
})

test_that("generate_panel_hash removes HGNC prefix before hashing", {
  # Same identifiers with and without HGNC prefix should produce same hash
  genes_with_prefix <- c("HGNC:12345", "HGNC:67890")
  genes_without_prefix <- c("12345", "67890")

  hash_with <- generate_panel_hash(genes_with_prefix)
  hash_without <- generate_panel_hash(genes_without_prefix)

  expect_equal(hash_with, hash_without)
})

test_that("generate_json_hash produces consistent hash for same input", {
  json_string <- '{"key": "value", "number": 123}'

  hash1 <- generate_json_hash(json_string)
  hash2 <- generate_json_hash(json_string)

  expect_equal(hash1, hash2)
})

test_that("generate_json_hash produces different hash for different inputs", {
  json1 <- '{"key": "value1"}'
  json2 <- '{"key": "value2"}'

  hash1 <- generate_json_hash(json1)
  hash2 <- generate_json_hash(json2)

  expect_false(hash1 == hash2)
})


# =============================================================================
# nest_gene_tibble() tests
# =============================================================================

test_that("nest_gene_tibble groups by symbol/hgnc_id/entities_count", {
  test_data <- tibble(
    symbol = c("GENE1", "GENE1", "GENE2"),
    hgnc_id = c(100, 100, 200),
    entities_count = c(2, 2, 1),
    extra_col = c("a", "b", "c")
  )

  result <- nest_gene_tibble(test_data)

  # Should have 2 rows (one per unique symbol/hgnc_id/entities_count combo)
  expect_equal(nrow(result), 2)
  expect_true("entities" %in% colnames(result))
})

test_that("nest_gene_tibble result has entities as list-column", {
  test_data <- tibble(
    symbol = c("GENE1", "GENE1", "GENE2"),
    hgnc_id = c(100, 100, 200),
    entities_count = c(2, 2, 1),
    extra_col = c("a", "b", "c")
  )

  result <- nest_gene_tibble(test_data)

  expect_true(is.list(result$entities))
  # First group (GENE1) should have 2 rows in its nested tibble
  expect_equal(nrow(result$entities[[1]]), 2)
})
