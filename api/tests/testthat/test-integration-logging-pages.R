# Log paging, sorting and deletion through the real handler and schema.

library(testthat)

logs_stack <- function(frame = parent.frame()) {
  env <- local_account_stack(frame)
  for (file in c(
    "functions/pagination-helpers.R", "functions/response-fields-helpers.R",
    "functions/filter-parser.R", "functions/logging-query-builders.R", "functions/logging-repository.R"
  )) {
    source_api_file(file, local = FALSE, envir = env)
  }
  suppressPackageStartupMessages({
    library(tidyr)
    library(tibble)
  })
  env$field_key_label <- identity
  env$serializers <- list(json = "json", xlsx = "xlsx")
  env$parse_sort_param <- extract_named_function("logging_endpoints.R", "parse_sort_param", env)
  env$host <- paste0("zz-pages-", Sys.getpid())
  pool <- env$pool
  host <- env$host
  withr::defer(
    DBI::dbExecute(pool, "DELETE FROM logging WHERE host = ?", params = list(host)),
    envir = frame, priority = "first"
  )
  # Ties and NULLs in every sortable column; FLOAT durations that have no exact
  # decimal form.
  for (i in 1:23) {
    DBI::dbExecute(
      pool,
      paste(
        "INSERT INTO logging (timestamp, address, agent, host, request_method, path, query, post,",
        "status, duration, file) VALUES (?, 'a', 'agent', ?, 'GET', '/api/x', '', '', ?, ?, 'f')"
      ),
      params = list(
        sprintf("2026-01-%02d 00:00:00", 1 + i %% 5), host,
        if (i %% 6 == 0) NA_integer_ else c(200L, 404L, 500L)[1 + i %% 3],
        if (i %% 7 == 0) NA_real_ else (i %% 4) / 7
      )
    )
  }
  env
}

extract_named_function <- function(endpoint_file, name, envir) {
  expressions <- parse(file.path(get_api_dir(), "endpoints", endpoint_file))
  for (expression in expressions) {
    if (is.call(expression) && identical(expression[[1]], as.name("<-")) &&
          identical(expression[[2]], as.name(name))) {
      return(eval(expression[[3]], envir))
    }
  }
  stop("not found: ", name)
}

logs_handler <- function(env, decorator, role = "Administrator") {
  handler <- extract_plumber_handler(
    file.path(get_api_dir(), "endpoints", "logging_endpoints.R"), decorator, env
  )
  function(...) {
    res <- make_mock_res()
    body <- handler(make_mock_req(user_id = 1L, user_role = role), res, ...)
    list(status = res$status, body = body, meta = body$meta)
  }
}

walk_pages <- function(list_logs, env, sort, page_size = 5) {
  ids <- integer(0)
  after <- 0
  previous <- list("null")
  for (page in 1:20) {
    result <- list_logs(
      sort = sort, filter = sprintf("contains(host,%s)", env$host),
      page_after = after, page_size = page_size
    )
    expect_equal(result$meta$currentPage, page, info = sort)
    expect_equal(result$meta$totalItems, 23L, info = sort)
    expect_equal(result$meta$totalPages, 5L, info = sort)
    # "previous" leads back to where this page's predecessor started.
    if (page > 2) expect_equal(result$meta$prevItemID, previous[[page - 1]], info = sort)
    if (page <= 2) expect_equal(result$meta$prevItemID, "null", info = sort)
    if (page == 1) last <- result$meta$lastItemID
    if (page == 5) expect_equal(after, last, info = sort)
    ids <- c(ids, result$body$data$id)
    after <- result$meta$nextItemID
    previous[[page + 1]] <- after
    if (identical(after, "null")) break
  }
  ids
}

test_that("every sort order shows every row once, in SQL order", {
  env <- logs_stack()
  list_logs <- logs_handler(env, "^#\\* @get /")
  for (column in env$LOGGING_ALLOWED_SORT_COLUMNS) {
    for (direction in c("-", "+")) {
      expected <- DBI::dbGetQuery(env$pool, sprintf(
        "SELECT id FROM logging WHERE host = '%s' %s", env$host,
        env$build_logging_order_clause(column, if (direction == "-") "DESC" else "ASC")
      ))$id
      expect_equal(walk_pages(list_logs, env, paste0(direction, column)), expected, info = column)
    }
  }
})

test_that("later pages do not load the table into R", {
  env <- logs_stack()
  largest <- 0L
  query <- env$db_execute_query
  env$db_execute_query <- function(...) {
    rows <- query(...)
    largest <<- max(largest, nrow(rows))
    rows
  }
  first <- logs_handler(env, "^#\\* @get /")(filter = sprintf("contains(host,%s)", env$host), page_size = 5)
  logs_handler(env, "^#\\* @get /")(
    filter = sprintf("contains(host,%s)", env$host), page_size = 5, page_after = first$meta$nextItemID
  )
  expect_equal(largest, 5L)
})

test_that("an unusable filter or sort is a 400, a vanished cursor gives page one", {
  env <- logs_stack()
  list_logs <- logs_handler(env, "^#\\* @get /")
  expect_equal(list_logs(filter = "or(contains(status,500),contains(status,404))")$status, 400L)
  expect_equal(list_logs(sort = "-post")$status, 400L)
  expect_error(list_logs(fields = "id,nope"), class = "error_400")

  gone <- list_logs(
    sort = "-status", filter = sprintf("contains(host,%s)", env$host), page_after = 2000000000
  )
  expect_equal(gone$meta$currentPage, 1L)
  expect_equal(gone$meta$prevItemID, "null")
})

test_that("only columns that can be sorted are announced as sortable", {
  env <- logs_stack()
  fspec <- logs_handler(env, "^#\\* @get /")(filter = sprintf("contains(host,%s)", env$host))$meta$fspec$fspec
  sortable <- stats::setNames(fspec$sortable, fspec$key)
  expect_true(sortable[["timestamp"]])
  expect_false(sortable[["path"]])
})

test_that("deleting logs needs an explicit age", {
  env <- logs_stack()
  delete_logs <- logs_handler(env, "^#\\* @delete /")
  before <- DBI::dbGetQuery(env$pool, "SELECT COUNT(*) AS n FROM logging")$n

  expect_error(delete_logs(), class = "error_400")
  expect_error(delete_logs(older_than_days = "all"), class = "error_400")
  expect_error(delete_logs(older_than_days = -1), class = "error_400")
  expect_equal(DBI::dbGetQuery(env$pool, "SELECT COUNT(*) AS n FROM logging")$n, before)
  expect_error(
    logs_handler(env, "^#\\* @delete /", role = "Curator")(older_than_days = 30),
    class = "error_403"
  )
})
