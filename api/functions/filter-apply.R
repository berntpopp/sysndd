# functions/filter-apply.R
#### Run the expressions built by generate_filter_expressions() and
#### generate_sort_expressions() (response-helpers.R): the matching predicates,
#### apply_filter_expressions() for collected tables,
#### collect_with_filter_pushdown() for lazy ones, and
#### apply_sort_expressions().
####
#### One rule set for both execution paths: SQL only narrows down which rows are
#### fetched, and the R predicates below always decide which rows are returned.
#### An endpoint therefore gives the same answer whichever path it takes.
####
#### Dependencies: dplyr, dbplyr, rlang, stringi, stringr, core/errors.R


# Text of a column as MySQL would show it.
.filter_column_text <- function(x) {
  if (is.character(x)) {
    return(x)
  }
  if (is.list(x)) {
    return(rep(NA_character_, length(x)))
  }
  if (inherits(x, "POSIXt")) {
    return(format(x, "%Y-%m-%d %H:%M:%S"))
  }
  if (is.logical(x)) {
    return(as.character(as.integer(x)))
  }
  text <- as.character(x)
  if (is.double(x) && !is.object(x)) {
    scientific <- which(grepl("e", text, fixed = TRUE))
    text[scientific] <- vapply(x[scientific], format, character(1),
      scientific = FALSE, trim = TRUE, digits = 15
    )
  }
  text
}


# Drop the differences the database collations ignore as well: accents here,
# case in the comparisons. Letters with their own identity (ß, ø) stay as they
# are, because LIKE compares character by character and would not find "ss".
.filter_fold <- function(text) {
  accented <- which(!stringi::stri_enc_isascii(text))
  text[accented] <- stringi::stri_trans_general(text[accented], "NFD; [:Mn:] Remove; NFC")
  text
}


.filter_detect <- function(folded, value) {
  # A literal search takes linear time, whatever the caller typed. The same
  # value as a regular expression could backtrack for minutes and block the
  # single-threaded API process.
  stringi::stri_detect_fixed(folded, .filter_fold(value), case_insensitive = TRUE)
}


#' Predicates behind the filter operators
#'
#' Called from the expressions `generate_filter_expressions()` builds. Values
#' are literal text; case and accents are ignored. NA never matches.
#'
#' @param x A column.
#' @param values,value Literal text to look for.
#' @param op One of "<", "<=", ">", ">=".
#' @return Logical vector along `x`.
#' @export
filter_text_any <- function(x, values) {
  folded <- .filter_fold(.filter_column_text(x))
  Reduce(`|`, lapply(values, function(value) .filter_detect(folded, value)))
}


#' @rdname filter_text_any
#' @export
filter_text_all <- function(x, values) {
  folded <- .filter_fold(.filter_column_text(x))
  Reduce(`&`, lapply(values, function(value) .filter_detect(folded, value)))
}


#' @rdname filter_text_any
#' @export
filter_text_equals <- function(x, value) {
  if (is.numeric(x)) {
    number <- suppressWarnings(as.numeric(value))
    return(if (is.na(number)) rep(FALSE, length(x)) else x == number)
  }
  fold <- function(text) stringi::stri_trans_tolower(.filter_fold(text))
  fold(.filter_column_text(x)) == fold(value)
}


#' @rdname filter_text_any
#' @export
filter_range <- function(x, op, value) {
  reject <- function(expected) {
    stop_for_bad_request(sprintf("Filter value '%s' must be %s for this column", value, expected))
  }

  if (inherits(x, c("Date", "POSIXt"))) {
    if (!grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}([ T][0-9:.]+)?$", value)) reject("a date (YYYY-MM-DD)")
    bound <- tryCatch(
      as.POSIXct(sub("T", " ", value, fixed = TRUE), tz = "UTC"),
      error = function(e) NA
    )
    if (is.na(bound)) reject("a date (YYYY-MM-DD)")
    left <- if (inherits(x, "Date")) as.numeric(x) * 86400 else as.numeric(as.POSIXct(x))
    right <- as.numeric(bound)
  } else if (is.numeric(x) || is.logical(x)) {
    left <- as.numeric(x)
    right <- suppressWarnings(as.numeric(value))
    if (is.na(right)) reject("a number")
  } else {
    # -1, 0 or 1 in dictionary order, ignoring case and accents like MySQL.
    left <- stringi::stri_cmp(
      .filter_column_text(x), value,
      opts_collator = stringi::stri_opts_collator(locale = "en", strength = 1L)
    )
    right <- 0
  }

  switch(op,
    "<" = left < right,
    "<=" = left <= right,
    ">" = left > right,
    ">=" = left >= right
  )
}


.has_filter <- function(filter_exprs) {
  length(filter_exprs) > 0L && nzchar(filter_exprs[[1]])
}


# Columns named by parsed expressions but missing from the table are a client
# mistake (400). They would otherwise surface as a 500 from dplyr.
.stop_for_missing_columns <- function(parsed, columns) {
  used <- unique(unlist(lapply(parsed, all.vars)))
  missing <- setdiff(used, c(columns, ".x"))
  if (length(missing) > 0L) {
    stop_for_bad_request(sprintf(
      "Column not allowed for this resource: '%s'", paste(missing, collapse = "', '")
    ))
  }
}


#' Filter a collected table with a generated filter expression
#'
#' @param data A tibble.
#' @param filter_exprs Result of `generate_filter_expressions()`.
#' @return The matching rows. Stops with a 400 if the filter names a column
#'   `data` lacks or compares a column with a value of the wrong type.
#' @export
apply_filter_expressions <- function(data, filter_exprs) {
  if (!.has_filter(filter_exprs)) {
    return(data)
  }
  parsed <- rlang::parse_exprs(filter_exprs)
  .stop_for_missing_columns(parsed, colnames(data))
  tryCatch(
    dplyr::filter(data, !!!parsed),
    error = function(e) {
      # dplyr wraps errors raised inside filter(); hand back the original 400.
      cause <- e
      while (!is.null(cause)) {
        if (inherits(cause, "error_400")) stop(cause)
        cause <- cause$parent
      }
      stop(e)
    }
  )
}


#' Sort a collected table with generated sort expressions
#'
#' @param data A tibble.
#' @param sort_exprs Result of `generate_sort_expressions()`.
#' @return `data`, sorted. Stops with a 400 if a sort column does not exist.
#' @export
apply_sort_expressions <- function(data, sort_exprs) {
  parsed <- rlang::parse_exprs(sort_exprs)
  .stop_for_missing_columns(parsed, colnames(data))
  dplyr::arrange(data, !!!parsed)
}


#' Rewrite a filter expression so that MySQL can run it
#'
#' The SQL form may match more rows than the R predicates (MySQL reads the text
#' "abc" as 0 when it compares it with a number, for instance) but never fewer.
#' That breaks under negation, so an expression containing `!` is not rewritten.
#' Neither is a range over words, because MySQL and R may order punctuation
#' differently.
#'
#' @param expr One parsed filter expression.
#' @return The rewritten expression, or NULL when it cannot be pushed down.
#' @export
filter_expression_for_sql <- function(expr) {
  detect <- function(column, values, combine) {
    values <- .filter_fold(if (is.call(values)) unlist(as.list(values)[-1]) else values)
    # LIKE and not str_detect(fixed()), which dbplyr turns into a REGEXP.
    parts <- lapply(values, function(value) {
      pattern <- paste0("%", gsub("([\\\\%_])", "\\\\\\1", value), "%")
      rlang::expr(!!column %like% !!pattern)
    })
    rlang::expr((!!Reduce(function(a, b) rlang::call2(combine, a, b), parts)))
  }
  rewrite <- function(node) {
    if (!is.call(node)) {
      return(node)
    }
    # Not rlang::call_name(), which looks through the `~` of a lambda.
    fn <- if (is.symbol(node[[1]])) as.character(node[[1]]) else ""
    switch(fn,
      filter_text_any = detect(node[[2]], node[[3]], "|"),
      filter_text_all = detect(node[[2]], node[[3]], "&"),
      filter_text_equals = rlang::call2("==", node[[2]], node[[3]]),
      filter_range = rlang::call2(node[[3]], node[[2]], node[[4]]),
      as.call(lapply(as.list(node), rewrite))
    )
  }
  range_over_words <- function(node) {
    if (!is.call(node)) {
      return(FALSE)
    }
    if (identical(node[[1]], quote(filter_range))) {
      return(!grepl("^-?[0-9][0-9.:T -]*$", node[[4]]))
    }
    any(vapply(as.list(node), range_over_words, logical(1)))
  }
  if ("!" %in% all.names(expr) || range_over_words(expr)) {
    return(NULL)
  }
  rewrite(expr)
}


#' Collect a lazy table, letting SQL apply a user filter when possible
#'
#' Shared list-endpoint pattern. The filter is pushed to MySQL to avoid
#' transferring rows that cannot match, then applied again in R, which has the
#' final say (see the file header). If MySQL cannot run it, the whole table is
#' collected instead and one diagnostic is logged. Sorting is left to the
#' caller, so endpoints can apply a custom (for example numeric) order.
#'
#' @param lazy_tbl A dbplyr lazy table (e.g. `pool %>% dplyr::tbl("publication")`).
#' @param filter_exprs Result of `generate_filter_expressions()`.
#' @param source_label Short label used in the fallback diagnostic message.
#' @return A collected, filtered, unsorted tibble.
#' @export
collect_with_filter_pushdown <- function(lazy_tbl, filter_exprs, source_label) {
  if (!.has_filter(filter_exprs)) {
    return(dplyr::collect(lazy_tbl))
  }
  parsed <- rlang::parse_exprs(filter_exprs)
  .stop_for_missing_columns(parsed, colnames(lazy_tbl))
  sql_exprs <- lapply(parsed, filter_expression_for_sql)

  candidates <- NULL
  if (!any(vapply(sql_exprs, is.null, logical(1)))) {
    candidates <- tryCatch(
      lazy_tbl %>%
        dplyr::filter(!!!sql_exprs) %>%
        dplyr::collect(),
      error = function(e) {
        message(sprintf(
          "[%s] SQL filter pushdown failed (%s); falling back to in-R filter",
          source_label, conditionMessage(e)
        ))
        NULL
      }
    )
  }
  if (is.null(candidates)) {
    candidates <- dplyr::collect(lazy_tbl)
  }
  apply_filter_expressions(candidates, filter_exprs)
}
