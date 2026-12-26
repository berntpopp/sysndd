# functions/filter-parser.R
#### Reads the public filter syntax into a tree of clauses.
#### response-helpers.R turns the tree into R source and filter-apply.R runs it.
####
#### Dependencies: stringi, stringr, core/errors.R,
####   response-helpers.R (.single_text_parameter())

FILTER_LOGIC_OPERATORS <- c("and", "or", "not")
FILTER_TEXT_OPERATORS <- c("equals", "contains", "any", "all")
FILTER_RANGE_OPERATORS <- c(
  lessThan = "<", lessOrEqual = "<=", lessThanOrEqual = "<=",
  greaterThan = ">", greaterOrEqual = ">=", greaterThanOrEqual = ">="
)
FILTER_MAX_DEPTH <- 5L
FILTER_MAX_CLAUSES <- 100L
# Longest accepted filter in bytes. A list of 3000 PMIDs fits.
FILTER_MAX_LENGTH <- 32768L
# Limit on the work of one filter, counted in searches of one column for one
# value. `any`/`all` in place of a column search about twenty columns for each
# value and spend as much as four values on setting the clause up. A lookup in
# another table costs a query.
FILTER_MAX_COST <- 4000L
FILTER_ANY_COLUMN_COST <- 20L
FILTER_ANY_COLUMN_CLAUSE_COST <- 80L
FILTER_LOOKUP_COST <- 400L
# Longest single value in characters. R cannot parse a string of 10,000 characters
# or more that contains a non-ASCII one.
FILTER_MAX_VALUE_LENGTH <- 5000L


#' Parse a filter string into a tree of clauses
#'
#' @description
#' Grammar (clauses are separated by commas and combined with AND):
#'
#'   operator(column,value)          equals, contains, lessThan, ...
#'   operator(column,value,value)    any, all
#'   and(...) / or(...) / not(...)   groups of clauses, may be nested
#'
#' Values are literal text. A value may contain parentheses, percent signs and
#' apostrophes; it ends at the parenthesis that closes its clause. Put a value
#' in single quotes to keep commas or outer spaces, and write a quote inside a
#' quoted value twice (`'it''s'`). Spaces around operators,
#' columns and unquoted values are ignored, and so are surplus commas between
#' clauses.
#'
#' A clause whose value is blank and not quoted, such as `contains(any, )` from
#' an empty form field, does not filter; `equals(column,)` looks for empty text.
#'
#' Anything else stops with a 400: a clause that is not understood must never
#' be skipped, because that would return more rows than the caller asked for.
#'
#' The API framework has already percent-decoded the string. It is decoded once
#' more only if it cannot be parsed as it is, for clients that encode twice.
#'
#' @param filter_string The filter query parameter.
#'
#' @return NULL for an empty filter (or the literal "null"), otherwise a group
#'   node: `list(op = "and"|"or"|"not", args = <nodes>)`. A clause node is
#'   `list(op, column, values)`.
#'
#' @export
parse_filter_string <- function(filter_string) {
  filter_string <- stringr::str_trim(
    .single_text_parameter(filter_string, "filter", FILTER_MAX_LENGTH)
  )
  if (filter_string %in% c("", "null")) {
    return(NULL)
  }

  tree <- tryCatch(.parse_filter_text(filter_string), error_400 = identity)
  if (inherits(tree, "error_400") && grepl("%[0-9A-Fa-f]{2}", filter_string)) {
    decoded <- tryCatch(utils::URLdecode(filter_string),
      warning = function(w) "", error = function(e) ""
    )
    if (validUTF8(decoded)) {
      Encoding(decoded) <- "UTF-8"
      tree <- tryCatch(.parse_filter_text(decoded), error_400 = function(e) tree)
    }
  }
  if (inherits(tree, "error_400")) {
    stop(tree)
  }
  tree
}


# Reading a filter must take time proportional to its length: each pattern below
# starts at one place only and uses possessive repeats (`*+`).

# Locate the `name(` positions that open a clause or a group. A name opens one
# only at the start, directly inside a group, or after `),`; anywhere else it is
# part of a value, such as "Epilepsy (early onset)".
.filter_operator_starts <- function(masked, chars) {
  pattern <- "(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*+)\\s*+\\("
  loc <- stringi::stri_locate_all_regex(masked, pattern, omit_no_match = TRUE)[[1]]
  names <- stringi::stri_match_all_regex(masked, pattern, omit_no_match = TRUE)[[1]]
  separator <- chars == "," | grepl("^\\s$", chars, perl = TRUE)
  # Index of the last character up to each place that is no separator, and the
  # number of commas up to it.
  last_solid <- c(0L, cummax(ifelse(separator, 0L, seq_along(chars))))
  commas <- c(0L, cumsum(chars == ","))

  starts <- list()
  group_opens <- integer(0)
  for (i in seq_len(nrow(loc))) {
    from <- loc[i, 1]
    open <- loc[i, 2]
    before <- last_solid[from]
    name <- names[i, 2]
    known <- name %in% c(
      FILTER_LOGIC_OPERATORS, FILTER_TEXT_OPERATORS, names(FILTER_RANGE_OPERATORS)
    )

    opens <- if (before == 0L || before %in% group_opens) {
      TRUE
    } else if (chars[before] == ")" && commas[from] > commas[before]) {
      # "), variant (rare)" is text, "),notEquals(" is an unknown operator.
      known || nchar(names[i, 1]) == nchar(name) + 1L
    } else {
      FALSE
    }
    if (!opens) next
    if (!known) {
      stop_for_bad_request(sprintf(
        "Unknown filter operator '%s'. Supported: %s. Quote a value that contains this text.",
        substr(name, 1L, 50L),
        paste(c(FILTER_TEXT_OPERATORS, names(FILTER_RANGE_OPERATORS), FILTER_LOGIC_OPERATORS),
          collapse = ", "
        )
      ))
    }
    if (name %in% FILTER_LOGIC_OPERATORS) group_opens <- c(group_opens, open)
    starts[[length(starts) + 1L]] <- list(op = name, from = from, open = open)
    if (length(starts) > FILTER_MAX_CLAUSES) {
      stop_for_bad_request(sprintf("Filter has more than %d clauses", FILTER_MAX_CLAUSES))
    }
  }
  starts
}


#' Remove the quotes around a filter value
#'
#' @param text Trimmed value as written in the filter.
#' @return The text between the quotes with each doubled quote written once, or
#'   `text` unchanged if it is not enclosed in single quotes.
#' @export
filter_unquote <- function(text) {
  if (nchar(text) < 2L || !startsWith(text, "'") || !endsWith(text, "'")) {
    return(text)
  }
  gsub("''", "'", substr(text, 2L, nchar(text) - 1L), fixed = TRUE)
}


# Trim values; an unquoted one also loses repeated inner spaces.
.filter_clean_values <- function(raw, masked) {
  raw <- stringr::str_trim(raw)
  quoted <- startsWith(raw, "'") & grepl("^\\s*+_++\\s*+$", masked, perl = TRUE)
  raw[quoted] <- vapply(raw[quoted], filter_unquote, character(1), USE.NAMES = FALSE)
  raw[!quoted] <- stringr::str_squish(raw[!quoted])
  list(text = raw, quoted = quoted)
}


# Split `column,value[,value...]` into a clause node. Without a value to look
# for, `values` is empty: a form that sends a blank field does not filter.
.parse_filter_clause <- function(op, raw, masked) {
  commas <- gregexpr(",", masked, fixed = TRUE)[[1]]
  if (commas[1] == -1L) {
    stop_for_bad_request(sprintf(
      "Malformed filter expression: expected %s(column,value)", op
    ))
  }
  if (!op %in% c("any", "all")) commas <- commas[1]
  if (length(commas) > FILTER_MAX_COST) .stop_for_large_filter()
  from <- c(1L, commas + 1L)
  to <- c(commas - 1L, nchar(raw))
  parts <- .filter_clean_values(substring(raw, from, to), substring(masked, from, to))
  values <- parts$text[-1]
  if (any(nchar(values) > FILTER_MAX_VALUE_LENGTH)) {
    stop_for_bad_request(sprintf(
      "A filter value is longer than %d characters", FILTER_MAX_VALUE_LENGTH
    ))
  }
  if (op != "equals") {
    filled <- nzchar(values)
    if (!any(filled) && (any(parts$quoted[-1]) || op %in% names(FILTER_RANGE_OPERATORS))) {
      stop_for_bad_request(sprintf("Filter operator '%s' needs a value", op))
    }
    values <- unique(values[filled])
  }
  list(op = op, column = parts$text[1], values = values)
}


# Blank out quoted values, so that nothing inside them looks like syntax. A
# quote opens a value only behind a comma, and closes it only in front of a
# comma or a closing parenthesis. Two quotes in a row are one apostrophe of the
# text and do not close it, unless no other quote does.
.mask_quoted_values <- function(text, chars) {
  opening <- stringi::stri_locate_all_regex(text, ",\\s*+'", omit_no_match = TRUE)[[1]]
  closing <- stringi::stri_locate_all_regex(text, "'(?=\\s*+[,)])", omit_no_match = TRUE)[[1]][, 1]
  # Number of quotes in a row up to each closing one.
  last_other <- cummax(ifelse(chars == "'", 0L, seq_along(chars)))
  row_length <- closing - last_other[closing]
  # The row that starts with the opening quote has one quote less inside.
  first <- findInterval(opening[, 2], closing) + 1L
  first <- c(closing, NA)[first]
  is_own_row <- last_other[first] < opening[, 2]
  closes_own_row <- !is.na(first) & is_own_row & (first - opening[, 2]) %% 2L == 1L
  unpaired <- closing[row_length %% 2L == 1L]
  behind <- ifelse(!is.na(first) & is_own_row, first, opening[, 2])
  later <- c(unpaired, NA)[findInterval(behind, unpaired) + 1L]
  closes_at <- ifelse(closes_own_row, first, ifelse(is.na(later), first, later))

  end <- 0L
  for (i in which(!is.na(closes_at))) {
    if (opening[i, 2] <= end) next
    end <- closes_at[i]
    chars[(opening[i, 1] + 1L):end] <- "_"
  }
  chars
}


.parse_filter_text <- function(text) {
  chars <- .mask_quoted_values(text, strsplit(text, "", fixed = TRUE)[[1]])
  masked <- paste(chars, collapse = "")

  starts <- .filter_operator_starts(masked, chars)
  is_separator <- function(from, to) grepl("^[\\s,]*+$", substr(masked, from, to), perl = TRUE)
  if (length(starts) == 0L || !is_separator(1L, starts[[1]]$from - 1L)) {
    stop_for_bad_request(
      "Malformed filter expression: expected operator(column,value), for example equals(symbol,MECP2)"
    )
  }

  stack <- list(list(op = "and", args = list()))
  for (i in seq_along(starts)) {
    start <- starts[[i]]
    is_last <- i == length(starts)
    end <- if (is_last) nchar(text) else starts[[i + 1L]]$from - 1L

    if (start$op %in% FILTER_LOGIC_OPERATORS) {
      if (is_last || !is_separator(start$open + 1L, end)) {
        stop_for_bad_request(sprintf(
          "Malformed filter expression: %s(...) must contain operator(column,value) clauses", start$op
        ))
      }
      stack[[length(stack) + 1L]] <- list(op = start$op, args = list())
      if (length(stack) > FILTER_MAX_DEPTH) {
        stop_for_bad_request("Malformed filter expression: too many nested groups")
      }
      next
    }

    # The clause text ends with its own closing parenthesis plus one for each
    # group that closes with it; parentheses before those belong to the value.
    body <- if (end > start$open) chars[(start$open + 1L):end] else character(0)
    solid <- which(!grepl("^[\\s,]$", body, perl = TRUE))
    body <- body[seq_len(max(0L, solid))]
    value_end <- max(0L, which(!grepl("^[\\s)]$", body, perl = TRUE)))
    closers <- rev(which(body == ")" & seq_along(body) > value_end))
    if (is_last) {
      n_close <- length(stack)
    } else {
      balanced <- vapply(seq_len(min(length(closers), length(stack))), function(k) {
        value <- body[seq_len(closers[k] - 1L)]
        sum(value == "(") == sum(value == ")")
      }, logical(1))
      n_close <- if (any(balanced)) which(balanced)[1] else 1L
    }
    if (length(closers) < n_close) {
      stop_for_bad_request("Malformed filter expression: mismatched parentheses")
    }

    body_end <- closers[n_close] - 1L
    clause <- .parse_filter_clause(
      start$op,
      substr(text, start$open + 1L, start$open + body_end),
      paste(body[seq_len(body_end)], collapse = "")
    )
    depth <- length(stack)
    stack[[depth]]$args[[length(stack[[depth]]$args) + 1L]] <- clause
    for (k in seq_len(n_close - 1L)) {
      depth <- length(stack)
      group <- stack[[depth]]
      stack[[depth]] <- NULL
      stack[[depth - 1L]]$args[[length(stack[[depth - 1L]]$args) + 1L]] <- group
    }
  }
  stack[[1]]
}


.stop_for_large_filter <- function() {
  stop_for_bad_request(paste(
    "The filter is too large. Use fewer clauses or values, or name a column instead of any/all.",
    "Store a long list of identifiers with /api/hash/create and filter with equals(hash,...)."
  ))
}
