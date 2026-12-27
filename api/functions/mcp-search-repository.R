# functions/mcp-search-repository.R
#
# Read-only candidate search helpers for the SysNDD MCP sidecar.

`%||%` <- function(x, y) {
  if (is.null(x)) y else x
}

mcp_search_tokens <- function(query, max_tokens = 6L) {
  query <- toupper(as.character(query %||% "")[1])
  tokens <- unlist(strsplit(query, "[^A-Z0-9]+", perl = TRUE), use.names = FALSE)
  tokens <- tokens[!is.na(tokens) & nzchar(tokens)]
  tokens <- tokens[nchar(tokens) > 1L | grepl("^[0-9]+$", tokens)]
  unique(utils::head(tokens, max(1L, as.integer(max_tokens))))
}

mcp_search_token_filter <- function(columns, token_like) {
  if (length(token_like) == 0L || length(columns) == 0L) {
    return(list(sql = "", params = list()))
  }

  filters <- character()
  params <- list()
  for (column in columns) {
    filters <- c(filters, rep(sprintf("UPPER(%s) LIKE UPPER(?)", column), length(token_like)))
    params <- c(params, as.list(token_like))
  }

  list(sql = paste(filters, collapse = " OR "), params = params)
}

# Relevance of each match tier. The SQL candidate order and the R ranking both
# read this table, so a LIMIT never cuts a row that would have ranked higher.
MCP_SEARCH_TIER_SCORES <- c(
  exact_identifier = 1000,
  exact_label = 900,
  alias = 850,
  previous = 850,
  phrase = 750,
  prefix = 650,
  synonym = 600,
  contains = 250
)

#' Escape LIKE wildcards so that `%`, `_` and `\` in user input match literally.
mcp_search_escape_like <- function(value) {
  gsub("([\\\\%_])", "\\\\\\1", as.character(value), perl = TRUE)
}

mcp_search_contains_pattern <- function(value) {
  paste0("%", mcp_search_escape_like(value), "%")
}

#' Candidate ORDER BY for a search statement that selects id, label,
#' description and match_tier: best tier first, then most matched tokens.
#' `columns` are the source expressions behind id, label and description.
mcp_search_candidate_order <- function(columns, token_like) {
  tiers <- names(sort(MCP_SEARCH_TIER_SCORES, decreasing = TRUE))
  terms <- sprintf("FIELD(match_tier, %s)", paste0("'", tiers, "'", collapse = ", "))
  if (length(token_like) > 0L) {
    haystack <- sprintf("UPPER(CONCAT_WS(' ', %s))", paste(columns, collapse = ", "))
    terms <- c(terms, sprintf(
      "(%s) DESC",
      paste(rep(sprintf("(%s LIKE UPPER(?))", haystack), length(token_like)), collapse = " + ")
    ))
  }
  list(
    sql = paste("ORDER BY", paste(c(terms, "label", "id"), collapse = ", ")),
    params = as.list(token_like)
  )
}

mcp_rank_search_candidates <- function(rows, query_tokens = NULL, query = NULL) {
  if (is.null(rows) || nrow(rows) == 0L) {
    return(tibble::as_tibble(rows %||% tibble::tibble()))
  }

  ranked <- tibble::as_tibble(rows)
  if (!"matched_field" %in% names(ranked)) ranked$matched_field <- NA_character_
  if (!"match_tier" %in% names(ranked)) ranked$match_tier <- "contains"
  tokens <- query_tokens %||% mcp_search_tokens(query %||% "")
  if (!"token_matches" %in% names(ranked) || length(tokens) > 0L) {
    haystacks <- toupper(paste(
      as.character(ranked$id %||% ""),
      as.character(ranked$label %||% ""),
      as.character(ranked$description %||% "")
    ))
    ranked$token_matches <- vapply(haystacks, function(value) {
      sum(vapply(tokens, function(token) grepl(token, value, fixed = TRUE), logical(1)))
    }, integer(1))
  }

  ranked$token_matches <- suppressWarnings(as.integer(ranked$token_matches))
  ranked$token_matches[is.na(ranked$token_matches)] <- 0L
  ranked$match_tier <- ifelse(
    ranked$match_tier %in% c("contains", NA_character_) & ranked$token_matches > 0L,
    "token_overlap",
    ranked$match_tier
  )
  ranked$score <- vapply(seq_len(nrow(ranked)), function(i) {
    tier <- as.character(ranked$match_tier[[i]] %||% "contains")
    token_matches <- ranked$token_matches[[i]]
    if (identical(tier, "token_overlap")) return(400 + 25 * token_matches)
    score <- unname(MCP_SEARCH_TIER_SCORES[tier])
    if (is.na(score)) 100 else score
  }, numeric(1))

  ranked <- ranked[order(-ranked$score, ranked$type, ranked$label, ranked$id), , drop = FALSE]
  rownames(ranked) <- NULL
  ranked
}
