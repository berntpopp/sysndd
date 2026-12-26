# tests/testthat/test-unit-filter-engine.R
#
# The public filter syntax: which strings are accepted, what they match, and
# what is rejected. The first table lists the filter strings the project itself
# produces (UI tables, drill-down links, cluster links, docs, API examples).
#
# PURE (no database). test-integration-filter-paths.R checks that MySQL and R
# return the same rows.

library(testthat)
suppressPackageStartupMessages({
  library(dplyr)
  library(stringr)
  library(tibble)
})

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/filter-parser.R", local = FALSE)
source_api_file("functions/response-helpers.R", local = FALSE)
source_api_file("functions/filter-apply.R", local = FALSE)

entities <- tibble::tribble(
  ~entity_id, ~symbol,  ~hgnc_id,    ~disease_ontology_name,                          ~category,    ~ndd_phenotype_word, ~entry_date,  ~modifier_phenotype_id,
  1L,         "MECP2",  "HGNC:6990", "Rett syndrome",                                 "Definitive", "Yes",               "2020-01-15", "1-HP:0001249,1-HP:0001250",
  2L,         "GRIN2B", "HGNC:4586", "Epileptic encephalopathy (early onset), type 1", "Definitive", "Yes",              "2021-02-10", "1-HP:0001250,5-HP:0000252",
  3L,         "GRIN1",  "HGNC:4584", "Huntington's disease-like 50%",                 "Limited",    "No",                "2022-03-20", "1-HP:0001249",
  4L,         "PHF6",   "HGNC:18145", "Börjeson-Forssman-Lehmann syndrome",           "Moderate",   "Yes",               "2023-04-01", NA,
  57L,        "ARID1B", "HGNC:18040", "Coffin-Siris syndrome",                        "Refuted",    "No",                "2024-05-05", "2-HP:0001250"
) %>%
  dplyr::mutate(
    entry_date = as.Date(entry_date),
    inheritance = c(
      "X-linked dominant inheritance", "Autosomal dominant inheritance",
      "Autosomal dominant inheritance", "X-linked recessive inheritance",
      "Autosomal dominant inheritance"
    )
  )

matching <- function(filter, data = entities, ...) {
  apply_filter_expressions(data, generate_filter_expressions(filter, ...))$entity_id
}

expect_bad_request <- function(filter, regexp = NULL, ...) {
  expect_error(matching(filter, ...), regexp, class = "error_400")
}

test_that("every filter string the project produces keeps its meaning", {
  cases <- list(
    # table toolbars: filterObjToStr()
    "contains(symbol,GRIN)" = 2:3,
    "contains(any,GRIN)" = 2:3,
    "equals(symbol,GRIN2B)" = 2,
    "contains(symbol,GRIN),any(category,Definitive,Moderate)" = 2,
    "any(category,Definitive,Moderate)" = c(1, 2, 4),
    "all(modifier_phenotype_id,HP:0001249)" = c(1, 3),
    "all(modifier_phenotype_id,HP:0001249,HP:0001250)" = 1,
    "any(modifier_phenotype_id,HP:0001249,HP:0001250)" = c(1, 2, 3, 57),
    # detail pages, curation lookups
    "equals(entity_id,57)" = 57,
    "contains(any,57)" = 57,
    "equals(hgnc_id,HGNC:4586)" = 2,
    "or(contains(symbol,rett),contains(disease_ontology_name,rett))" = 1,
    # drill-down links: time plot, home statistics, correlograms, counts
    "contains(ndd_phenotype_word,Yes),any(category,Definitive),lessThan(entry_date,2021-01-01)" = 1,
    "any(category,Definitive),any(inheritance,X-linked dominant inheritance,X-linked recessive inheritance)" = 1,
    "contains(ndd_phenotype_word,Yes),any(category,Definitive),all(modifier_phenotype_id,1-HP:0001250,1-HP:0001249)" = 1,
    "contains(ndd_phenotype_word,No)" = c(3, 57),
    # documentation and API examples
    "equals(category,'Definitive'),any(inheritance,'X-linked')" = 1,
    "equals(category,'Definitive'),any(inheritance,'Autosomal dominant','X-linked')" = 1:2,
    "contains(any,macrocephaly)" = integer(0),
    "any(category,Moderate,Limited),equals(ndd_phenotype_word,Yes)" = 4,
    "and(contains(symbol,GRIN),equals(category,Limited))" = 3,
    "not(equals(category,Definitive),equals(category,Limited))" = c(4, 57)
  )
  for (filter in names(cases)) {
    expect_equal(matching(filter), as.integer(cases[[filter]]), info = filter)
  }
  expect_equal(matching(""), entities$entity_id)
  expect_equal(matching("null"), entities$entity_id)
})

test_that("comma lists are alternatives in any() and requirements in all()", {
  expect_equal(matching("any(symbol,MECP2,PHF6)"), c(1L, 4L))
  expect_equal(matching("any(symbol, MECP2 , PHF6 )"), c(1L, 4L))
  expect_equal(matching("any(symbol,MECP2,)"), 1L) # a stray comma adds nothing
  expect_equal(matching("all(disease_ontology_name,syndrome,siris)"), 57L)
  # Quotes keep a comma inside one value.
  expect_equal(matching("any(disease_ontology_name,'onset), type 1','Rett')"), 1:2)
  expect_equal(matching("any(disease_ontology_name,'syndrome,siris')"), integer(0))
})

test_that("values are literal text, not patterns", {
  for (value in c("[", "*", "(", ")", "a(b", "a)b", "\\", "\\Q", "+", "?", "|", "^", "$", "{2}", "GR.N", "GRIN2B|MECP2")) {
    expect_equal(matching(sprintf("contains(symbol,%s)", value)), integer(0), info = value)
    expect_equal(matching(sprintf("contains(any,%s)", value)),
      if (value == "(" || value == ")") 2L else integer(0),
      info = value
    )
  }
})

test_that("a value built to make a regular expression backtrack stays cheap", {
  long <- tibble::tibble(entity_id = 1:50, text = strrep("a", 5000))
  elapsed <- system.time(
    expect_equal(matching("contains(any,.*.*.*.*.*.*.*.*!)", long), integer(0))
  )[["elapsed"]]
  expect_lt(elapsed, 5)
  # The parser itself must not be slower than linear by much either.
  hostile <- paste0("contains(any,", strrep("(", 4000), strrep(")", 4000), strrep("',", 2000), ")")
  elapsed <- system.time(try(parse_filter_string(hostile), silent = TRUE))[["elapsed"]]
  expect_lt(elapsed, 5)
})

test_that("values may contain parentheses, percent signs and quotes", {
  full_name <- "Epileptic encephalopathy (early onset), type 1"
  expect_equal(matching(sprintf("equals(disease_ontology_name,'%s')", full_name)), 2L)
  expect_equal(matching(sprintf("equals(disease_ontology_name,%s)", full_name)), 2L)
  expect_equal(matching("contains(disease_ontology_name,(early onset))"), 2L)
  # An unbalanced parenthesis inside a value does not swallow the next clause.
  expect_equal(matching("contains(disease_ontology_name,(early)"), 2L)
  expect_equal(matching("contains(disease_ontology_name,(early),equals(symbol,MECP2)"), integer(0))
  expect_equal(matching("contains(disease_ontology_name,onset)),equals(category,Definitive)"), 2L)
  expect_equal(matching("and(contains(disease_ontology_name,(early onset)),equals(symbol,GRIN2B))"), 2L)
  expect_equal(matching("contains(disease_ontology_name,50%)"), 3L)
  expect_equal(matching("contains(disease_ontology_name,Huntington's)"), 3L)
  expect_equal(matching("contains(disease_ontology_name,'Huntington's')"), 3L)
  expect_equal(matching("contains(disease_ontology_name,'Huntington''s')"), 3L)
  # Syntax inside quotes is text.
  expect_equal(matching("equals(symbol,'x),equals(symbol,MECP2')"), integer(0))
})

test_that("matching ignores case and accents, but not punctuation", {
  expect_equal(matching("contains(symbol,mecp2)"), 1L)
  expect_equal(matching("equals(symbol,mecp2)"), 1L)
  expect_equal(matching("any(category,DEFINITIVE)"), 1:2)
  expect_equal(matching("contains(disease_ontology_name,borjeson)"), 4L)
  expect_equal(matching("contains(disease_ontology_name,BÖRJESON)"), 4L)
  expect_equal(matching("contains(disease_ontology_name,Coffin Siris)"), integer(0))
})

test_that("spaces and surplus commas around clauses do not change the result", {
  expected <- 3L
  for (filter in c(
    "and(equals(category,Limited), equals(symbol,GRIN1))",
    "and( equals( category , Limited ) , equals( symbol , GRIN1 ) )",
    " equals(category,Limited) ,  equals(symbol,GRIN1) ",
    ",equals(category,Limited),,equals(symbol,GRIN1),"
  )) {
    expect_equal(matching(filter), expected, info = filter)
  }
})

test_that("groups can be nested", {
  expect_equal(matching("or(and(equals(symbol,MECP2),equals(category,Definitive)),equals(symbol,PHF6))"), c(1L, 4L))
  expect_equal(matching("equals(ndd_phenotype_word,Yes),or(equals(symbol,MECP2),equals(symbol,GRIN1))"), 1L)
  expect_equal(matching("not(and(equals(category,Definitive),contains(symbol,GRIN)))"), c(1L, 3L, 4L, 57L))
  expect_bad_request(paste0(strrep("not(", 50), "equals(symbol,A)", strrep(")", 50)), "nested")
  expect_bad_request(paste(rep("equals(symbol,A)", 200), collapse = ","), "more than")
})

test_that("a clause that is not understood is a 400, never a broader result", {
  expect_bad_request("notEquals(category,Limited)", "Unknown filter operator 'notEquals'")
  expect_bad_request("equal(symbol,MECP2)", "Unknown filter operator")
  expect_bad_request("Equals(symbol,MECP2)", "Unknown filter operator")
  expect_bad_request("equals(category,Limited),notEquals(symbol,MECP2)", "Unknown filter operator")
  expect_bad_request("not(foo(symbol,x))", "Unknown filter operator")
  expect_bad_request("category")
  expect_bad_request("symbol==MECP2")
  expect_bad_request("equals(symbol)", "expected equals\\(column,value\\)")
  expect_bad_request("equals(symbol,MECP2", "parentheses")
  expect_bad_request("and(equals(symbol,MECP2)", "parentheses")
  expect_bad_request("and(symbol)", "must contain")
  expect_bad_request("and()", "must contain")
  expect_bad_request("and(foo,equals(symbol,MECP2))", "must contain")
  expect_bad_request("equals(symbol,A)garbage")
  expect_bad_request("contains(symbol,'')", "needs a value")
  expect_bad_request("any(category,'')", "needs a value")
  expect_bad_request("contains(symbol,\xff)", "UTF-8")
})

test_that("an unknown column is a 400 with and without an allowlist", {
  expect_bad_request("equals(nope,1)", "Column not allowed")
  expect_bad_request("equals(nope,1)", "Column not allowed", allowed_columns = c("symbol"))
  expect_error(
    apply_sort_expressions(entities, generate_sort_expressions("nope")),
    "Column not allowed",
    class = "error_400"
  )
  expect_error(generate_sort_expressions("any"), class = "error_400")
})

test_that("range operators compare by column type", {
  expect_equal(matching("lessThan(entity_id,4)"), 1:3)
  expect_equal(matching("lessOrEqual(entity_id,4)"), 1:4)
  expect_equal(matching("lessThanOrEqual(entity_id,'4')"), 1:4)
  expect_equal(matching("greaterThan(entity_id,4)"), 57L)
  expect_equal(matching("greaterOrEqual(entity_id,4)"), c(4L, 57L))
  expect_equal(matching("greaterThanOrEqual(entity_id,4)"), c(4L, 57L))
  expect_equal(matching("greaterThan(entry_date,2022-03-20)"), c(4L, 57L))
  expect_equal(matching("greaterOrEqual(entry_date,2022-03-20)"), c(3L, 4L, 57L))
  expect_equal(matching("lessThan(symbol,g)"), 57L)
})

test_that("a range operator that cannot be applied is a 400", {
  expect_bad_request("lessThan(any,5)", "single column")
  expect_bad_request("greaterThan(all,5)", "single column")
  expect_bad_request("lessThan(entity_id,abc)", "a number")
  expect_bad_request("lessThan(entry_date,abc)", "a date")
  expect_bad_request("lessThan(entry_date,2022-13-45)", "a date")
  expect_bad_request("lessThan(entry_date,)", "needs a value")
})

test_that("a filter that arrives encoded twice is decoded, a percent value is not", {
  expect_equal(matching("equals%28symbol%2CMECP2%29"), 1L)
  expect_equal(matching("equals(symbol%2CMECP2)"), 1L)
  expect_equal(parse_filter_string("contains(symbol,50%25)")$args[[1]]$values, "50%25")
  expect_bad_request("equals%28symbol%ZZ")
})

test_that("columns that are not text are compared as MySQL shows them", {
  data <- tibble::tibble(
    entity_id = 1:2,
    score = c(100000, 0.5),
    flag = c(TRUE, FALSE),
    stamp = as.POSIXct(c("2024-01-02 00:00:00", "2024-01-02 03:04:05"), tz = "UTC")
  )
  expect_equal(matching("contains(score,100000)", data), 1L)
  expect_equal(matching("equals(score,0.50)", data), 2L)
  expect_equal(matching("equals(score,abc)", data), integer(0))
  expect_equal(matching("equals(flag,1)", data), 1L)
  expect_equal(matching("contains(stamp,03:04)", data), 2L)
  expect_equal(matching("greaterThan(stamp,2024-01-02 00:00:00)", data), 2L)
  expect_equal(matching("greaterOrEqual(stamp,2024-01-02T03:04:05)", data), 2L)
})

test_that("a date stands for its whole day", {
  data <- tibble::tibble(
    entity_id = 1:4,
    stamp = as.POSIXct(c("2020-01-01 00:00:00", "2020-01-01 05:00:00", "2020-01-02 00:00:00", NA), tz = "UTC"),
    day = as.Date(c("2020-01-01", "2020-01-01", "2020-01-02", NA))
  )
  for (column in c("stamp", "day")) {
    on_day <- function(op) matching(sprintf("%s(%s,2020-01-01)", op, column), data)
    expect_equal(on_day("equals"), 1:2, info = column)
    expect_equal(on_day("lessOrEqual"), 1:2, info = column)
    expect_equal(on_day("lessThan"), integer(0), info = column)
    expect_equal(on_day("greaterOrEqual"), 1:3, info = column)
    expect_equal(on_day("greaterThan"), 3L, info = column)
  }
  expect_equal(matching("equals(stamp,2020-01-01T05:00:00Z)", data), 2L)
  expect_equal(matching("equals(stamp,2020-01-01 05:00)", data), 2L)
  expect_equal(matching("lessThan(stamp,2020-01-01T05:00:00Z)", data), 1L)
  expect_equal(matching("equals(stamp,abc)", data), integer(0))
  expect_bad_request("lessThan(entry_date,2020-01-01T25:99)", "a date")
})

test_that("a blank value from an empty form field does not filter", {
  for (filter in c("contains(any,)", "contains(any, )", "any(category, , )", "all(symbol,)", "not(contains(symbol, ))")) {
    expect_equal(matching(filter), c(1:4, 57L), info = filter)
  }
  expect_equal(matching("contains(any, ),equals(category,Limited)"), 3L)
  expect_equal(matching("contains(any, ),and(contains(symbol, )),equals(category,Limited)"), 3L)
  expect_bad_request("contains(nope, )", "Column not allowed", allowed_columns = "symbol")
})

test_that("a doubled quote inside a quoted value is one apostrophe", {
  values <- function(filter) parse_filter_string(filter)$args[[1]]$values
  expect_equal(values("contains(any,'a''),b')"), "a'),b")
  expect_equal(values("any(term,'patients'', and',x)"), c("patients', and", "x"))
  expect_equal(values("any(term,x,'it''s','''')"), c("x", "it's", "'"))
  expect_equal(values("equals(term,'')"), "")
  # Written by hand, without doubling.
  expect_equal(values("equals(term,'it's')"), "it's")
  expect_equal(values("equals(term,'patients'')"), "patients'")
  expect_equal(filter_unquote("'a''b'"), "a'b")
  expect_equal(filter_unquote("a''b'"), "a''b'")
})

test_that("reading a filter takes time proportional to its length", {
  n <- 30000L
  texts <- c(
    strrep("a", n), paste0("contains(any,", strrep("a", n), ")"),
    paste0("contains(any", strrep(",'a", n %/% 3L), ")"),
    paste0("contains(any,'", strrep("a ' ", n %/% 4L), "')"),
    paste0("contains(any,a", strrep(" ", n), "b)"),
    paste0("contains(any,a", strrep(",", n), "b)"),
    paste0("contains(any,", strrep(")", n), "b)"),
    paste0("contains(any,", strrep("a(", n %/% 2L), ")"),
    paste0(strrep("a", n), "%20")
  )
  elapsed <- system.time(for (text in texts) {
    tryCatch(generate_filter_expressions(text), error_400 = identity)
  })[["elapsed"]]
  # Quadratic time is about half a minute for each of them.
  expect_lt(elapsed, 20)

  too_long <- paste0("contains(any,", strrep("a", FILTER_MAX_LENGTH), ")")
  expect_bad_request(too_long, "filter parameter is too long")
  expect_error(generate_sort_expressions(strrep("a", 5000)), "sort parameter is too long", class = "error_400")
})

test_that("a filter that would search too much is a 400", {
  some <- function(n) paste0("~", seq_len(n), collapse = ",")
  expect_bad_request(sprintf("any(any,%s)", some(300)), "too large")
  expect_bad_request(sprintf("all(any,%s)", some(300)), "too large")
  expect_bad_request(paste(rep("contains(any,x)", 60), collapse = ","), "too large")
  expect_bad_request(sprintf("any(symbol,%s)", some(4500)), "too large")
  expect_bad_request(paste(rep("equals(hash,x)", 60), collapse = ","), "too large")
  # A free-text search, every phenotype with every modifier, the PMIDs of a gene.
  expect_equal(matching("contains(any,GRIN)"), 2:3)
  expect_equal(matching(sprintf("any(modifier_phenotype_id,1-HP:0001249,%s)", some(200))), c(1L, 3L))
  expect_equal(matching(sprintf("any(entity_id,57,%s)", paste(39000000 + 1:3000, collapse = ","))), 57L)
})

test_that("a long list of values finds what each value alone finds", {
  letters <- c("a", "b", "c", ".", "\\", "(", "[", "*", " ", "|", "+", "{", "^", "$", "\u00e9", "\u0439")
  words <- function(n, longest) {
    vapply(seq_len(n), function(i) paste(sample(letters, sample(longest, 1), TRUE), collapse = ""), "")
  }
  withr::with_seed(11, {
    for (i in 1:40) {
      texts <- c(NA, "", words(100, 12))
      values <- words(sample(5:80, 1), 6)
      one_by_one <- Reduce(`|`, lapply(values, function(value) filter_text_any(texts, value)))
      expect_identical(filter_text_any(texts, values), one_by_one)
    }
  })
  nested <- vapply(1:200, function(n) paste0(strrep("s", n), "b"), "")
  expect_equal(filter_text_any(c("xssb", "sss", NA), nested), c(TRUE, FALSE, NA))
})

test_that("a column is folded once for all clauses of a filter", {
  folded <- 0L
  fold <- .filter_fold
  env <- environment(filter_text_any)
  assign(".filter_fold", function(text) {
    if (length(text) > 1L) folded <<- folded + 1L
    fold(text)
  }, envir = env)
  withr::defer(assign(".filter_fold", fold, envir = env))
  expect_equal(matching("contains(any,GRIN),contains(any,HGNC),contains(symbol,1),not(contains(any,zzz))"), 3L)
  expect_equal(folded, ncol(entities))
})

test_that("a filter given twice is a 400", {
  expect_bad_request(list("equals(symbol,A)", "equals(symbol,B)"), "only once")
  expect_error(generate_sort_expressions(c("symbol", "category")), "only once", class = "error_400")
})

test_that("missing values never match, negated or not", {
  data <- tibble::tibble(entity_id = 1:2, note = c("x", NA))
  expect_equal(matching("contains(note,x)", data), 1L)
  expect_equal(matching("not(contains(note,y))", data), 1L)
  expect_equal(matching("lessThan(note,z)", data), 1L)
})

# ---------------------------------------------------------------------------
# hash clauses
# ---------------------------------------------------------------------------

with_stored_hash <- function(json, code) {
  original <- if (exists("hash_find_by_value", envir = globalenv())) base::get("hash_find_by_value", envir = globalenv())
  assign("hash_find_by_value", function(hash_value) {
    if (identical(hash_value, "abc123")) tibble::tibble(hash_256 = "abc123", json_text = json) else tibble::tibble()
  }, envir = globalenv())
  on.exit(if (is.null(original)) {
    rm("hash_find_by_value", envir = globalenv())
  } else {
    assign("hash_find_by_value", original, envir = globalenv())
  })
  force(code)
}

test_that("a hash clause is combined with the other clauses", {
  with_stored_hash('[{"entity_id":1},{"entity_id":2},{"entity_id":3}]', {
    expect_equal(matching("equals(hash,abc123)"), 1:3)
    expect_equal(matching("equals(hash,abc123),any(category,Definitive),contains(symbol,GRIN)"), 2L)
    expect_equal(matching("contains(symbol,GRIN),equals(hash,abc123)"), 2:3)
    expect_equal(matching("or(equals(hash,abc123),equals(symbol,PHF6))"), 1:4)
    expect_equal(matching("not(equals(hash,abc123))"), c(4L, 57L))
  })
})

test_that("an unusable hash clause is an error", {
  with_stored_hash('[{"symbol":"MECP2"}]', {
    expect_error(matching("equals(hash,unknown)"), "Hash not found", class = "error_404")
    expect_bad_request("contains(hash,abc)", "only supports equals")
    expect_bad_request("equals(hash,abc123)", "Column not allowed", allowed_columns = c("entity_id"))
  })
})

test_that("stored hash values cannot become code", {
  with_stored_hash("[{\"symbol\":\"a'); stop('executed'); c('\"}]", {
    expect_equal(matching("equals(hash,abc123)"), integer(0))
  })
  with_stored_hash("[{\"system('id')\":1}]", {
    expect_bad_request("equals(hash,abc123)", "Invalid filter/sort column token")
  })
})

test_that("a value too long for R's parser is a bad request, a long one works", {
  data <- tibble::tibble(name = c("a", strrep("\u00e9", 5000)))
  filter_by <- function(value) {
    apply_filter_expressions(
      data, generate_filter_expressions(sprintf("equals(name,%s)", value))
    )
  }
  expect_equal(nrow(filter_by(strrep("\u00e9", 5000))), 1L)
  expect_error(filter_by(strrep("\u00e9", 5001)), class = "error_400")
})
