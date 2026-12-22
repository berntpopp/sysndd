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


# Fold text for comparison: drop accents, then case, because the database
# collations ignore both. Letters with their own identity (ß, ø) stay as they
# are.
.filter_fold <- function(text) {
  accented <- which(!stringi::stri_enc_isascii(text))
  marks_removed <- stringi::stri_replace_all_charclass(
    stringi::stri_trans_nfd(text[accented]), "[\\p{Mn}]", ""
  )
  text[accented] <- stringi::stri_trans_nfc(marks_removed)
  # The Greek sigma has a second lower-case form at the end of a word.
  stringi::stri_replace_all_fixed(stringi::stri_trans_tolower(text), "\u03c2", "\u03c3")
}


# Columns folded for the running apply_filter_expressions() call, by address of
# the column. A filter can name a column in every clause, and folding a long
# text column takes far longer than searching it.
.filter_state <- new.env(parent = emptyenv())
.filter_state$columns <- NULL

# Folded distinct texts of a column and the row each belongs to. Columns such as
# the category repeat a few texts, which then need to be searched only once.
.filter_column <- function(x) {
  key <- rlang::obj_address(x)
  known <- .filter_state$columns[[key]]
  if (!is.null(known)) {
    return(known)
  }
  text <- .filter_column_text(x)
  distinct <- unique(text)
  # `x` is kept so that its address cannot be reused while the entry exists.
  column <- list(x = x, texts = .filter_fold(distinct), rows = match(text, distinct))
  if (!is.null(.filter_state$columns)) {
    .filter_state$columns[[key]] <- column
  }
  column
}


# A regular expression for "one of these literals". Shared beginnings are written
# once, so that the search tries each of them once at every place and does not
# compare thousands of similar values one after the other. All characters are
# escaped: nothing the caller typed is read as a pattern.
.literal_pattern <- function(values, depth = 0L) {
  escape <- function(text) gsub("([][\\\\^$.|?*+(){}])", "\\\\\\1", text)
  # PCRE allows 250 nested groups.
  if (length(values) == 1L || depth >= 100L) {
    return(paste(escape(values), collapse = "|"))
  }
  groups <- split(values, substr(values, 1L, 1L))
  paste(vapply(groups, function(group) {
    if (length(group) == 1L) {
      return(escape(group))
    }
    # `values` is sorted: what the first and the last share, all of them share.
    ends <- strsplit(group[c(1L, length(group))], "", fixed = TRUE)
    n <- min(lengths(ends))
    shared <- match(FALSE, ends[[1]][seq_len(n)] == ends[[2]][seq_len(n)], nomatch = n + 1L) - 1L
    rest <- substring(group, shared + 1L)
    beginning <- escape(substr(group[1], 1L, shared))
    # A text that contains the shorter value need not be asked for the longer.
    if (!all(nzchar(rest))) {
      return(beginning)
    }
    paste0(beginning, "(?:", .literal_pattern(rest, depth + 1L), ")")
  }, character(1)), collapse = "|")
}


# Which texts contain at least one of the values?
.filter_detect_any <- function(texts, values) {
  if (length(values) <= 4L) {
    return(Reduce(`|`, lapply(values, function(value) stringi::stri_detect_fixed(texts, value))))
  }
  values <- sort(values, method = "radix")
  # PCRE also limits the size of a pattern.
  chunks <- split(values, cumsum(nchar(values, "bytes")) %/% 4000L)
  found <- rep(FALSE, length(texts))
  for (chunk in chunks) {
    open <- which(!found)
    found[open] <- grepl(.literal_pattern(chunk), texts[open], perl = TRUE, useBytes = TRUE)
  }
  found[is.na(texts)] <- NA
  found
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
  column <- .filter_column(x)
  .filter_detect_any(column$texts, unique(.filter_fold(values)))[column$rows]
}


#' @rdname filter_text_any
#' @export
filter_text_all <- function(x, values) {
  column <- .filter_column(x)
  found <- !is.na(column$texts)
  for (value in unique(.filter_fold(values))) {
    open <- which(found)
    if (length(open) == 0L) break
    found[open] <- stringi::stri_detect_fixed(column$texts[open], value)
  }
  found[is.na(column$texts)] <- NA
  found[column$rows]
}


# Read a date (`YYYY-MM-DD`) or a time in UTC. Returns NULL for other text, else
# `start` in seconds and whether it stands for the whole day.
.filter_time <- function(value) {
  pattern <- "^([0-9]{4}-[0-9]{2}-[0-9]{2})(?:[ T]([0-9]{2}:[0-9]{2})(:[0-9]{2}(?:[.][0-9]+)?)?Z?)?$"
  parts <- stringi::stri_match_first_regex(value, pattern)
  if (is.na(parts[1])) {
    return(NULL)
  }
  whole_day <- is.na(parts[3])
  clock <- if (whole_day) "00:00" else parts[3]
  seconds <- if (is.na(parts[4])) ":00" else parts[4]
  start <- as.numeric(as.POSIXct(
    strptime(paste0(parts[2], " ", clock, seconds), "%Y-%m-%d %H:%M:%OS", tz = "UTC")
  ))
  if (is.na(start)) NULL else list(start = start, whole_day = whole_day)
}


# A date or time column in the unit of `time`: seconds, or the start of the day
# when `time` names a whole day.
.filter_time_column <- function(x, time) {
  seconds <- if (inherits(x, "Date")) as.numeric(x) * 86400 else as.numeric(as.POSIXct(x))
  if (time$whole_day) floor(seconds / 86400) * 86400 else seconds
}


#' @rdname filter_text_any
#' @export
filter_text_equals <- function(x, value) {
  if (is.numeric(x)) {
    number <- suppressWarnings(as.numeric(value))
    return(if (is.na(number)) rep(FALSE, length(x)) else x == number)
  }
  if (inherits(x, c("Date", "POSIXt"))) {
    time <- .filter_time(value)
    return(if (is.null(time)) rep(FALSE, length(x)) else .filter_time_column(x, time) == time$start)
  }
  column <- .filter_column(x)
  (column$texts == .filter_fold(value))[column$rows]
}


#' @rdname filter_text_any
#' @export
filter_range <- function(x, op, value) {
  reject <- function(expected) {
    stop_for_bad_request(sprintf("Filter value '%s' must be %s for this column", value, expected))
  }

  if (inherits(x, c("Date", "POSIXt"))) {
    time <- .filter_time(value)
    if (is.null(time)) reject("a date (YYYY-MM-DD)")
    left <- .filter_time_column(x, time)
    right <- time$start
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
  .filter_state$columns <- list()
  on.exit(.filter_state$columns <- NULL, add = TRUE)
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


# Up to this many column searches MySQL narrows the rows down. LIKE runs once per
# value, column and row, so beyond that fetching the table is the faster way.
FILTER_SQL_MAX_SEARCHES <- 100L

#' Rewrite a filter expression so that MySQL can run it
#'
#' The SQL form may match more rows than the R predicates (MySQL reads the text
#' "abc" as 0 when it compares it with a number, for instance) but never fewer.
#' That breaks under negation, so an expression containing `!` is not rewritten.
#' Neither is a range over words, because MySQL and R may order punctuation
#' differently, or an equality with a time of day.
#'
#' MySQL is trusted with plain ASCII text only. Collations differ in what they
#' take for the same letter outside ASCII, so every row with such text is
#' fetched and left to the R predicates.
#'
#' @param expr One parsed filter expression.
#' @return The rewritten expression, or NULL when it cannot be pushed down.
#' @export
filter_expression_for_sql <- function(expr) {
  searches <- 0L
  chain <- function(conditions, combine) {
    Reduce(function(a, b) rlang::call2(combine, a, b), conditions)
  }
  # Unknown functions reach SQL as they are.
  or_beyond_ascii <- function(column, conditions) {
    beyond <- rlang::expr(LENGTH(!!column) != CHAR_LENGTH(!!column))
    rlang::expr((!!chain(c(conditions, beyond), "|")))
  }
  detect <- function(column, values, combine, weight) {
    values <- unique(.filter_fold(if (is.call(values)) unlist(as.list(values)[-1]) else values))
    plain <- stringi::stri_enc_isascii(values)
    if (combine == "&" && !all(plain)) {
      return(or_beyond_ascii(column, list()))
    }
    if (length(values) > 1L && combine == "|" && all(grepl("^[0-9]+$", values))) {
      # A long list of identifiers, such as PMIDs, is one search.
      searches <<- searches + weight
      pattern <- paste(values, collapse = "|")
      return(or_beyond_ascii(column, list(rlang::expr(as.character(!!column) %REGEXP% !!pattern))))
    }
    # LIKE and not str_detect(fixed()), which dbplyr turns into a REGEXP.
    parts <- lapply(values[plain], function(value) {
      pattern <- paste0("%", gsub("([\\\\%_])", "\\\\\\1", value), "%")
      rlang::expr(!!column %like% !!pattern)
    })
    searches <<- searches + weight * length(parts)
    or_beyond_ascii(column, if (length(parts) > 0L) list(chain(parts, combine)))
  }
  equals <- function(column, value, weight) {
    searches <<- searches + weight
    time <- .filter_time(value)
    if (grepl("^[A-Za-z0-9:_.-]*[0-9][A-Za-z0-9:_.-]*$", value) && is.null(time)) {
      # Identifiers (57, GRIN2B, HGNC:4586) are ASCII, and only a plain
      # comparison can use an index.
      rlang::expr((!!column == !!value))
    } else if (is.null(time)) {
      or_beyond_ascii(column, list(rlang::expr(!!column == !!.filter_fold(value))))
    } else if (time$whole_day) {
      rlang::expr((!!column %like% !!paste0(value, "%")))
    } else {
      stop_unsupported()
    }
  }
  range <- function(column, op, value, weight) {
    searches <<- searches + weight
    time <- .filter_time(value)
    is_day <- !is.null(time) && time$whole_day
    if (!is_day && !grepl("^-?[0-9][0-9.]*$", value)) {
      stop_unsupported()
    }
    if (is_day && op == "<=") {
      # The day itself counts up to its last second.
      op <- "<"
      value <- format(as.Date(value) + 1L)
    }
    or_beyond_ascii(column, list(rlang::call2(op, column, value)))
  }
  stop_unsupported <- function() rlang::abort("", class = "filter_not_in_sql")

  rewrite <- function(node, weight = 1L) {
    if (!is.call(node)) {
      return(node)
    }
    # Not rlang::call_name(), which looks through the `~` of a lambda.
    fn <- if (is.symbol(node[[1]])) as.character(node[[1]]) else ""
    if (fn %in% c("if_any", "if_all")) weight <- FILTER_ANY_COLUMN_COST
    switch(fn,
      "!" = stop_unsupported(),
      filter_text_any = detect(node[[2]], node[[3]], "|", weight),
      filter_text_all = detect(node[[2]], node[[3]], "&", weight),
      filter_text_equals = equals(node[[2]], node[[3]], weight),
      filter_range = range(node[[2]], node[[3]], node[[4]], weight),
      as.call(lapply(as.list(node), rewrite, weight = weight))
    )
  }
  rewritten <- tryCatch(rewrite(expr), filter_not_in_sql = function(e) NULL)
  if (searches > FILTER_SQL_MAX_SEARCHES) NULL else rewritten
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
