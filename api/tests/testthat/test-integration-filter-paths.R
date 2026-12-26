# tests/testthat/test-integration-filter-paths.R
#
# A filter must return the same rows whether MySQL narrows the table first
# (collect_with_filter_pushdown) or R filters the collected table
# (apply_filter_expressions). Runs both on a real MySQL table that contains the
# values where databases and R tend to disagree.

library(testthat)
suppressPackageStartupMessages({
  library(dplyr)
  library(stringr)
  library(tibble)
})

source_api_file("core/errors.R", local = FALSE)
source_api_file("functions/db-helpers.R", local = FALSE)
source_api_file("functions/hash-repository.R", local = FALSE)
source_api_file("functions/filter-parser.R", local = FALSE)
source_api_file("functions/response-helpers.R", local = FALSE)
source_api_file("functions/filter-apply.R", local = FALSE)

local_filter_table <- function(con) {
  DBI::dbExecute(con, "
    CREATE TEMPORARY TABLE filter_paths (
      id INT PRIMARY KEY,
      name VARCHAR(200) NULL,
      score DOUBLE NULL,
      n INT NULL,
      day DATE NULL,
      stamp DATETIME NULL
    ) DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_0900_ai_ci", immediate = TRUE)
  rows <- list(
    list(1L, "Rett syndrome", 100000, 1L, "2020-01-01", "2020-01-01 00:00:00"),
    list(2L, "RETT SYNDROME", 0.5, 10L, "2020-01-02", "2020-01-01 12:00:00"),
    list(3L, "Börjeson syndrome", 0.0001, 100L, "2021-12-31", "2021-12-31 23:59:59"),
    list(4L, "100% penetrant", 1e-7, 0L, "2022-06-01", NA),
    list(5L, "under_score", 12345.678, -5L, NA, "2022-06-01 06:07:08"),
    list(6L, "Huntington's (HD) type 1, early", NA, NA, "2023-01-01", "2023-01-01 00:00:00"),
    list(7L, "back\\slash [x] a*b", 1, 7L, "2023-01-01", "2023-01-01 00:00:00"),
    list(8L, NA, 2, 8L, "2024-01-01", "2024-01-01 00:00:00"),
    list(9L, "", 3, 9L, "2024-01-01", "2024-01-01 00:00:00"),
    list(10L, "straße", 4, 11L, "2024-01-01", "2024-01-01 00:00:00"),
    list(11L, "underXscore", 5, 12L, "2024-01-01", "2024-01-01 00:00:00")
  )
  for (row in rows) {
    DBI::dbExecute(con, "INSERT INTO filter_paths VALUES (?, ?, ?, ?, ?, ?)", params = row)
  }
}

with_filter_table <- function(code) {
  skip_if_no_test_db()
  con <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(con))
  local_filter_table(con)
  code(dplyr::tbl(con, "filter_paths"))
}

test_that("SQL pushdown and in-R filtering return the same rows", {
  filters <- list(
    "contains(name,rett)" = 1:2,
    "equals(name,rett syndrome)" = 1:2,
    "equals(name,RETT)" = integer(0),
    "contains(name,borjeson)" = 3L,
    "equals(name,Borjeson Syndrome)" = 3L,
    "contains(name,100%)" = 4L,
    "contains(name,%)" = 4L,
    "contains(name,under_score)" = 5L,
    "contains(name,strasse)" = integer(0),
    "lessThan(name,c)" = c(3L, 4L, 7L, 9L),
    "contains(name,stra)" = 10L,
    "contains(name,_)" = 5L,
    "contains(name,(HD))" = 6L,
    "contains(name,Huntington's)" = 6L,
    "any(name,'type 1, early',Rett)" = c(1L, 2L, 6L),
    "all(name,huntington,early)" = 6L,
    "contains(name,\\)" = 7L,
    "contains(name,[x])" = 7L,
    "contains(name,a*b)" = 7L,
    "contains(name,.*)" = integer(0),
    "equals(name,)" = 9L,
    "equals(score,100000)" = 1L,
    "equals(score,0.5)" = 2L,
    "equals(score,abc)" = integer(0),
    "equals(n,0)" = 4L,
    "equals(n,abc)" = integer(0),
    "contains(n,10)" = 2:3,
    "greaterThan(n,9)" = c(2L, 3L, 10L, 11L),
    "lessOrEqual(n,0)" = 4:5,
    "equals(day,2023-01-01)" = 6:7,
    "contains(day,2020-01)" = 1:2,
    "lessThan(day,2020-01-02)" = 1L,
    "greaterOrEqual(day,2024-01-01)" = 8:11,
    "contains(stamp,12:00)" = 2L,
    "greaterThan(stamp,2020-01-01)" = c(3L, 5:11),
    "equals(stamp,2020-01-01)" = 1:2,
    "equals(stamp,2020-01-01T12:00:00Z)" = 2L,
    "lessOrEqual(stamp,2020-01-01)" = 1:2,
    "lessOrEqual(day,2020-01-01)" = 1L,
    "lessThan(stamp,2020-01-01T12:00:00Z)" = 1L,
    "any(id,1,2,3,99999999)" = c(1:3, 10:11),
    "equals(id,1)" = 1L,
    "or(equals(id,1),contains(name,early))" = c(1L, 6L),
    "and(contains(name,rett),lessThan(score,1))" = 2L,
    "not(contains(name,rett))" = c(3:7, 9:11),
    "not(greaterThan(n,8))" = c(1L, 4L, 5L, 7L, 8L),
    "contains(any,rett)" = 1:2,
    "contains(any,early)" = 6L,
    "contains(any,2021)" = 3L,
    "contains(any,12345.678)" = 5L,
    "all(any,rett)" = 1:2
  )
  with_filter_table(function(lazy) {
    everything <- dplyr::collect(lazy)
    for (filter in names(filters)) {
      exprs <- generate_filter_expressions(filter)
      expected <- as.integer(filters[[filter]])
      expect_equal(sort(apply_filter_expressions(everything, exprs)$id), expected, info = paste("R:", filter))
      expect_equal(
        sort(collect_with_filter_pushdown(lazy, exprs, "test")$id), expected,
        info = paste("SQL:", filter)
      )
    }
    # Outside the table above: names() converts to the native encoding.
    for (filter in c("contains(name,B\u00d6RJ)", "equals(name,b\u00d6rjeson syndrome)")) {
      exprs <- generate_filter_expressions(filter)
      expect_equal(apply_filter_expressions(everything, exprs)$id, 3L)
      expect_equal(collect_with_filter_pushdown(lazy, exprs, "test")$id, 3L)
    }
  })
})

test_that("SQL keeps rows whose text MySQL and R fold differently", {
  # Cyrillic short i, dotless i, and a mark that stands apart from its letter.
  texts <- c("\u0439", "\u0438", "Kad\u0131n", "Me\u0301nie\u0301re", "x\u0301y", "\u03a3\u03bf\u03c6\u03cc\u03c2", "8")
  filters <- list(
    c("contains(name,\u0438)", 1:2), c("contains(name,\u0439)", 1:2), c("equals(name,\u0438)", 1:2),
    c("equals(name,8\u0301)", 7), c("contains(name,\u0131)", 3), c("contains(name,kad)", 3), c("contains(name,meni)", 4),
    c("contains(name,xy)", 5), c("any(name,xy,\u0439)", 1, 2, 5), c("all(name,x,y)", 5), c("contains(any,xy)", 5),
    c("contains(name,\u03bf\u03c6\u03bf\u03c3)", 6)
  )
  with_filter_table(function(lazy) {
    con <- dbplyr::remote_con(lazy)
    DBI::dbExecute(con, "DELETE FROM filter_paths")
    for (i in seq_along(texts)) {
      DBI::dbExecute(con, "INSERT INTO filter_paths (id, name) VALUES (?, ?)", params = list(i, texts[i]))
    }
    everything <- dplyr::collect(lazy)
    for (case in filters) {
      exprs <- generate_filter_expressions(case[1])
      expect_equal(sort(apply_filter_expressions(everything, exprs)$id), as.integer(case[-1]), info = case[1])
      expect_equal(sort(collect_with_filter_pushdown(lazy, exprs, "test")$id), as.integer(case[-1]), info = case[1])
    }
  })
})

test_that("a filter with many values is not sent to MySQL value by value", {
  many <- function(column, values) {
    expr <- rlang::parse_expr(generate_filter_expressions(sprintf("any(%s,%s)", column, paste(values, collapse = ","))))
    filter_expression_for_sql(expr)
  }
  expect_null(many("name", paste0("v", 1:500)))
  expect_null(many("any", paste0("v", 1:50)))
  # Identifiers are one search, however many there are.
  expect_length(gregexpr("%REGEXP%", paste(deparse(many("id", 39000001:39000500)), collapse = ""))[[1]], 1L)
})

test_that("filters without a negation really run in MySQL", {
  with_filter_table(function(lazy) {
    for (filter in c(
      "contains(name,rett)", "any(name,a,b)", "all(name,a,b)", "equals(name,x)", "contains(any,rett)",
      "lessThan(day,2020-01-02)", "or(equals(id,1),equals(id,2))"
    )) {
      expect_message(
        collect_with_filter_pushdown(lazy, generate_filter_expressions(filter), "test"),
        NA
      )
    }
  })
})

test_that("invalid filters are a 400 on the SQL path too", {
  with_filter_table(function(lazy) {
    run <- function(filter) {
      collect_with_filter_pushdown(lazy, generate_filter_expressions(filter), "test")
    }
    expect_error(run("equals(nope,1)"), "Column not allowed", class = "error_400")
    expect_error(run("lessThan(day,abc)"), class = "error_400")
    expect_error(run("lessThan(n,abc)"), class = "error_400")
  })
})

# ---------------------------------------------------------------------------
# table_hash
# ---------------------------------------------------------------------------

# db-helpers.R closes a plain connection after each statement, so this needs a
# real pool. A pool cannot span one rolled-back transaction; the row is deleted
# instead.
with_test_pool <- function(code) {
  skip_if_no_test_db()
  config <- get_test_config()
  test_pool <- pool::dbPool(
    RMariaDB::MariaDB(),
    dbname = config$dbname, host = config$host, port = as.integer(config$port),
    user = config$user, password = config$password, maxSize = 1
  )
  withr::defer(pool::poolClose(test_pool))
  withr::defer(rm("pool", envir = globalenv()))
  assign("pool", test_pool, envir = globalenv())
  code(test_pool)
}

test_that("reading a stored hash and posting it again both renew it", {
  with_test_pool(function(con) {
    if (!DBI::dbExistsTable(con, "table_hash")) skip("table_hash missing")
    forget <- function() DBI::dbExecute(con, "DELETE FROM table_hash WHERE hash_256 = 'filterpaths'")
    forget()
    withr::defer(forget())
    age <- function() {
      DBI::dbGetQuery(con, "SELECT TIMESTAMPDIFF(DAY, last_used_at, NOW()) AS d FROM table_hash WHERE hash_256 = 'filterpaths'")$d
    }
    make_old <- function() {
      DBI::dbExecute(con, "UPDATE table_hash SET last_used_at = NOW() - INTERVAL 200 DAY WHERE hash_256 = 'filterpaths'")
      expect_equal(as.integer(age()), 200L)
    }
    DBI::dbExecute(con, "INSERT INTO table_hash (hash_256, json_text, target_endpoint)
                         VALUES ('filterpaths', '[{\"id\":1},{\"id\":2}]', '/api/gene')")

    make_old()
    exprs <- generate_filter_expressions("equals(hash,filterpaths),greaterThan(id,1)")
    expect_equal(apply_filter_expressions(tibble::tibble(id = 1:3), exprs)$id, 2L)
    expect_equal(as.integer(age()), 0L)

    make_old()
    expect_true(hash_exists("filterpaths"))
    expect_equal(as.integer(age()), 0L)
    expect_false(hash_exists("filterpaths-unknown"))

    # two requests that both found the hash missing
    make_old()
    expect_equal(hash_create("filterpaths", "[]", "/api/gene"), "filterpaths")
    expect_equal(as.integer(age()), 0L)
    expect_equal(nrow(hash_find_by_value("filterpaths")), 1L)
  })
})
