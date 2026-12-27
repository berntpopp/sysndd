# functions/response-helpers.R
#### Query building, sorting, and filtering helpers
#### (validate_query_column, generate_sort_expressions,
####  generate_filter_expressions)
#### Split from helper-functions.R in v11.0 phase D2.
#### Field selection, cursor pagination, and field-spec helpers were extracted
#### into response-fields-helpers.R in WP8 (#401, part of #346).
####
#### Dependencies (loaded by start_sysndd_api.R):
####   dplyr, tibble, stringr, stringi, rlang, jsonlite
####   filter-parser.R (parse_filter_string())
####   filter-apply.R (defines the predicates the filter expressions call, and
####   apply_filter_expressions() / collect_with_filter_pushdown() to run them)
####   hash-repository.R (hash_find_by_value(), for equals(hash,...) clauses)


#' Assert a column identifier is a bare identifier and (optionally) allowlisted.
#'
#' Rejects anything that is not a simple column token (letters/digits/underscore)
#' or, when `allowed_columns` is non-NULL, is absent from it. Special cross-column
#' tokens "any"/"all" are always permitted. When `allowed_columns` is NULL the
#' allowlist check is skipped (legacy callers) but the bare-identifier check still
#' applies, so syntax like `system(`, backticks, `)`, `~`, `::` can never reach
#' parse_exprs().
#'
#' @param column A character string with the column token to validate.
#' @param allowed_columns A character vector of permitted column names, or NULL
#'   to skip the allowlist check (bare-identifier check still applies).
#'
#' @return Invisibly TRUE on success; stops with an informative message on failure.
#'
#' @export
validate_query_column <- function(column, allowed_columns = NULL) {
  if (column %in% c("any", "all")) {
    return(invisible(TRUE))
  }
  if (!grepl("^[A-Za-z][A-Za-z0-9_]*$", column)) {
    stop_for_bad_request(sprintf("Invalid filter/sort column token: '%s'", column))
  }
  if (!is.null(allowed_columns) && !(column %in% allowed_columns)) {
    stop_for_bad_request(sprintf("Column not allowed for this resource: '%s'", column))
  }
  invisible(TRUE)
}


#' Escape a value for safe interpolation into a single-quoted R string literal
#' that is subsequently parsed by `rlang::parse_exprs()`.
#'
#' Filter/hash values reach `parse_exprs()` as pasted R source; an unescaped
#' quote or backslash lets attacker-controlled data break out of the string
#' literal into executable R / injected SQL (RCE). Backslash is escaped first so
#' an escaped quote is not itself re-doubled. (#security filter-value injection)
#'
#' Characters outside ASCII become `\u` escapes, because `parse_exprs()` would
#' garble them when the process does not run in a UTF-8 locale.
#'
#' @param x A value (coerced to character) to embed inside single quotes.
#' @return The value with backslashes, single quotes and non-ASCII characters
#'   escaped.
escape_r_string_literal <- function(x) {
  x <- enc2utf8(as.character(x))
  x <- gsub("\\", "\\\\", x, fixed = TRUE)
  x <- gsub("'", "\\'", x, fixed = TRUE)
  accented <- which(!stringi::stri_enc_isascii(x))
  x[accented] <- vapply(lapply(x[accented], utf8ToInt), function(points) {
    text <- intToUtf8(points, multiple = TRUE)
    text[points > 127L] <- sprintf("\\U{%x}", points[points > 127L])
    paste(text, collapse = "")
  }, character(1))
  x
}


#' Columns a public list endpoint may sort/filter on, derived from the view.
#'
#' Queries the view via the global `pool` connection and returns its column
#' names, extended with the always-permitted cross-column tokens "any" and
#' "all". The result is memoised per view name for the process lifetime.
#'
#' Returns NULL on any pool/DB error so that call sites can pass the result
#' directly to `generate_filter_expressions(allowed_columns = ...)` or
#' `generate_sort_expressions(allowed_columns = ...)` without additional
#' checking — NULL disables the allowlist check (legacy behavior) while the
#' bare-identifier guard still applies. Only a successful lookup is remembered,
#' so one failed query does not switch the allowlist off until the next restart.
#'
#' @param view_name A character string naming the database view or table.
#'
#' @return A character vector of permitted column names (always includes "any"
#'   and "all"), or NULL on error (disables allowlist, bare-identifier check
#'   still applies).
#'
#' @export
allowed_columns_for_view <- function(view_name) {
  tryCatch(.view_columns_mem(view_name), error = function(e) NULL)
}

# memoise() does not store a call that stops.
.view_columns_mem <- memoise::memoise(function(view_name) {
  cols <- colnames(pool %>% dplyr::tbl(view_name) %>% utils::head(0) %>% dplyr::collect())
  if (length(cols) == 0L) {
    stop("no columns found for ", view_name)
  }
  unique(c(cols, "any", "all"))
})


# Longest accepted sort in bytes, enough to name every column of a table.
SORT_MAX_LENGTH <- 2048L

# One text parameter as sent by the client. A parameter given twice arrives as a
# vector or list.
.single_text_parameter <- function(value, name, max_length) {
  if (length(value) > 1L) {
    stop_for_bad_request(sprintf("The %s parameter may be given only once", name))
  }
  value <- if (length(value) == 0L) "" else as.character(value[[1]])
  if (is.na(value) || !validUTF8(value)) {
    stop_for_bad_request(sprintf("Malformed %s expression: not valid UTF-8 text", name))
  }
  # Before anything reads the text: the later steps may not see endless input.
  if (nchar(value, "bytes") > max_length) {
    stop_for_bad_request(sprintf(
      "The %s parameter is too long (at most %d characters)", name, max_length
    ))
  }
  value
}


#' Generate sort expressions to parse
#'
#' @description
#' This function generates sort expressions based on a provided sort string.
#' The sort string should contain column names separated by commas, with an
#' optional "+" or "-" prefix indicating ascending or descending order,
#' respectively. The function returns a list of expressions for sorting.
#'
#' @param sort_string A character string containing the column names to sort by,
#'   separated by commas. Prefix column names with "+" for ascending order or
#'   "-" for descending order.
#' @param unique_id A character string representing the unique ID column name,
#'   with a default value of "entity_id".
#' @param allowed_columns A character vector of permitted column names, or NULL
#'   to skip the allowlist check while still enforcing the bare-identifier rule.
#'
#' @return
#' A character vector containing sort expressions based on the input sort
#' string and the unique ID column.
#'
#' @examples
#' generate_sort_expressions("+name,-age")
#' generate_sort_expressions("name,-age", unique_id = "id")
#'
#' @export
#' @seealso
#' For more information on how the sort string is parsed, see the following
#' resources:
#' \url{https://dplyr.tidyverse.org/reference/desc.html} for details on how
#' the "desc()" function is used to sort in descending order.
generate_sort_expressions <- function(sort_string, unique_id = "entity_id", allowed_columns = NULL) {
  sort_string <- .single_text_parameter(sort_string, "sort", SORT_MAX_LENGTH)
  # split the sort input by comma and compute
  # directions based on presence of + or - in front of the string
  sort_tibble <- as_tibble(str_split(
    str_replace_all(sort_string, fixed(" "), ""), ","
  )[[1]]) %>%
    dplyr::select(column = value) %>%
    mutate(direction = case_when(
      str_sub(column, 1, 1) == "+" ~ "asc",
      str_sub(column, 1, 1) == "-" ~ "desc",
      TRUE ~ "asc",
    )) %>%
    mutate(column = case_when(
      str_sub(column, 1, 1) == "+" ~ str_sub(column, 2, -1),
      str_sub(column, 1, 1) == "-" ~ str_sub(column, 2, -1),
      TRUE ~ column,
    ))

  # Validate every parsed column BEFORE building paste0 expressions that reach
  # parse_exprs(). This rejects injected tokens regardless of allowlist state.
  for (col in sort_tibble$column) {
    if (col %in% c("any", "all")) {
      stop_for_bad_request(sprintf("Cannot sort by '%s'; name a column", col))
    }
    validate_query_column(col, allowed_columns)
  }

  sort_tibble <- sort_tibble %>%
    mutate(exprs = case_when(
      direction == "asc" ~ column,
      direction == "desc" ~ paste0("desc(", column, ")"),
    )) %>%
    unique() %>%
    group_by(column) %>%
    mutate(count = n())

  sort_list <- sort_tibble$exprs

  # and check if entity_id is in the resulting list,
  # if not append to the list for unique sorting
  if (!(unique_id %in% sort_list ||
          paste0("desc(", unique_id, ")") %in% sort_list)) {
    sort_list <- append(sort_list, unique_id)
  }

  return(sort_list)
}


# Refuse a filter that would keep the single-threaded API process busy.
.check_filter_cost <- function(tree, lookup_columns) {
  cost <- function(node) {
    if (node$op %in% FILTER_LOGIC_OPERATORS) {
      return(sum(vapply(node$args, cost, numeric(1))))
    }
    if (node$column %in% lookup_columns) {
      return(FILTER_LOOKUP_COST)
    }
    if (node$column %in% c("any", "all")) {
      return(FILTER_ANY_COLUMN_CLAUSE_COST + FILTER_ANY_COLUMN_COST * length(node$values))
    }
    length(node$values)
  }
  if (cost(tree) > FILTER_MAX_COST) .stop_for_large_filter()
}


# `column %in% c(...)` for the rows a stored identifier list names. Reading the
# list through the repository also marks it as used, which keeps it from being
# pruned.
.filter_hash_expression <- function(clause, allowed_columns) {
  if (clause$op != "equals") {
    stop_for_bad_request("The hash column only supports equals(hash,value)")
  }
  stored <- hash_find_by_value(clause$values)
  if (nrow(stored) != 1L) {
    stop_for_not_found("Hash not found.")
  }
  identifiers <- jsonlite::fromJSON(stored$json_text[[1]])

  # SECURITY (#CRITICAL): the stored column name AND values are
  # attacker-controlled (POST /api/hash/create body) and are interpolated into
  # R source that reaches parse_exprs(). Validate the column as a bare
  # identifier and escape the values, so neither can become code.
  hash_col <- colnames(identifiers)[1]
  validate_query_column(hash_col, allowed_columns)
  hash_values <- vapply(as.list(identifiers)[[1]], escape_r_string_literal, character(1))
  paste0(hash_col, " %in% c('", paste(hash_values, collapse = "','"), "')")
}


# Build the R source for one clause. Columns are validated and values escaped
# here, before anything reaches parse_exprs(). NULL for a clause with a blank
# value, which does not filter.
.filter_clause_expression <- function(clause, operations_allowed, allowed_columns,
                                      column_resolvers) {
  if (!clause$op %in% operations_allowed) {
    stop_for_bad_request(sprintf("Filter operator '%s' is not allowed here", clause$op))
  }
  if (length(clause$values) == 0L && clause$column %in% c(names(column_resolvers), "hash")) {
    return(NULL)
  }
  if (clause$column %in% names(column_resolvers)) {
    return(column_resolvers[[clause$column]](clause))
  }
  if (clause$column == "hash") {
    return(.filter_hash_expression(clause, allowed_columns))
  }
  validate_query_column(clause$column, allowed_columns)
  if (length(clause$values) == 0L) {
    return(NULL)
  }

  literals <- paste0("'", escape_r_string_literal(clause$values), "'")
  value <- if (length(literals) == 1L) literals else paste0("c(", paste(literals, collapse = ", "), ")")

  if (clause$op %in% names(FILTER_RANGE_OPERATORS)) {
    if (clause$column %in% c("any", "all")) {
      stop_for_bad_request(sprintf("Filter operator '%s' needs a single column", clause$op))
    }
    return(sprintf(
      "filter_range(%s, '%s', %s)", clause$column, FILTER_RANGE_OPERATORS[[clause$op]], value
    ))
  }

  predicate <- switch(clause$op,
    equals = "filter_text_equals",
    contains = "filter_text_any",
    any = "filter_text_any",
    all = "filter_text_all"
  )
  switch(clause$column,
    any = sprintf("if_any(everything(), ~ %s(.x, %s))", predicate, value),
    all = sprintf("if_all(everything(), ~ %s(.x, %s))", predicate, value),
    sprintf("%s(%s, %s)", predicate, clause$column, value)
  )
}


#' Generate a filter expression to parse
#'
#' @description
#' Translates the public filter syntax (see [parse_filter_string()]) into R
#' source for `rlang::parse_exprs()`. Run the result with
#' `apply_filter_expressions()` on a collected table or
#' `collect_with_filter_pushdown()` on a lazy one, never with a bare
#' `dplyr::filter()`: those two give every endpoint the same matching rules and
#' turn an unusable column or value into a 400.
#'
#' Matching ignores case and accents and treats values as literal text:
#'   - `equals(column,value)`: the whole value matches
#'   - `contains(column,text)`: the column contains the text
#'   - `any(column,a,b)`: it contains at least one of the texts
#'   - `all(column,a,b)`: it contains every one of them
#'   - `lessThan`, `lessOrEqual`, `greaterThan`, `greaterOrEqual` (and the
#'     `...ThanOrEqual` spellings) compare numbers, dates or text by column type
#' The column `any` / `all` means "in at least one / in every column". The
#' column `hash` looks up a stored identifier list.
#' `not(a,b)` keeps rows that match neither clause.
#'
#' @param filter_string A character string containing the filter conditions.
#' @param operations_allowed Comma-separated operators this caller accepts.
#' @param allowed_columns Permitted column names, or NULL to skip that check
#'   (`apply_filter_expressions()` still rejects columns the table lacks).
#' @param column_resolvers Named list of functions for virtual columns that live
#'   outside the filtered table. Each gets the clause node and returns R source.
#'
#' @return
#' A character string with one R expression, or "" when there is no filter.
#'
#' @examples
#' generate_filter_expressions("contains(symbol,GRIN),any(category,Definitive,Moderate)")
#' generate_filter_expressions("or(equals(symbol,'MECP2'),equals(symbol,'CDKL5'))")
#'
#' @export
#' @seealso
#' The syntax follows \url{https://www.jsonapi.net/usage/reading/filtering.html}.
generate_filter_expressions <- function(
  filter_string,
  operations_allowed =
    "equals,contains,any,all,lessThan,greaterThan,lessOrEqual,greaterOrEqual,lessThanOrEqual,greaterThanOrEqual",
  allowed_columns = NULL,
  column_resolvers = list()
) {
  operations_allowed <- stringr::str_trim(strsplit(operations_allowed, ",", fixed = TRUE)[[1]])
  if (!all(operations_allowed %in% c(FILTER_TEXT_OPERATORS, names(FILTER_RANGE_OPERATORS)))) {
    stop("Some requested operations are not supported.")
  }

  tree <- parse_filter_string(filter_string)
  if (is.null(tree)) {
    return("")
  }

  .check_filter_cost(tree, c(names(column_resolvers), "hash"))

  build <- function(node) {
    if (!node$op %in% FILTER_LOGIC_OPERATORS) {
      return(.filter_clause_expression(node, operations_allowed, allowed_columns, column_resolvers))
    }
    parts <- lapply(node$args, function(arg) {
      part <- build(arg)
      is_open_group <- arg$op %in% c("and", "or") && length(arg$args) > 1L
      if (is_open_group && !is.null(part)) paste0("(", part, ")") else part
    })
    parts <- unlist(parts)
    if (is.null(parts)) {
      return(NULL)
    }
    switch(node$op,
      and = paste(parts, collapse = " & "),
      or = paste(parts, collapse = " | "),
      not = paste0("!(", paste(parts, collapse = " | "), ")")
    )
  }
  build(tree) %||% ""
}
