# functions/search-ranking.R
#### Ranking and response shape shared by the /search routes.
####
#### Dependencies: dplyr, tidyr, stringr, stringdist, core/errors.R

SEARCH_MIN_RESULTS <- 10L
SEARCH_NEAR_MATCH <- 0.1
# Longer than any searchable name. The distance to every candidate takes time in
# proportion to this length.
SEARCH_TERM_MAX_LENGTH <- 500L


#' Read the search term from the path
#'
#' @param searchterm The path segment, still percent-encoded.
#' @return The term without surplus spaces; stops with a 400 if it is too long.
#' @export
read_search_term <- function(searchterm) {
  term <- stringr::str_squish(utils::URLdecode(searchterm))
  if (nchar(term) > SEARCH_TERM_MAX_LENGTH) {
    stop_for_bad_request(sprintf(
      "The search term is too long (at most %d characters)", SEARCH_TERM_MAX_LENGTH
    ))
  }
  term
}


#' Rank search candidates by their distance to the search term
#'
#' Keeps every near match, and at least the ten closest candidates.
#'
#' @param candidates Tibble with one searchable value per row.
#' @param searchterm The search term.
#' @param column Name of the column holding the searchable value.
#' @param tie_breaker Name of the column that orders equally distant rows.
#' @return The kept rows, closest first, with the added column `searchdist`
#'   (Jaro-Winkler distance ignoring case; 0 is an exact match).
#' @export
rank_search_matches <- function(candidates, searchterm, column = "result", tie_breaker = column) {
  ranked <- candidates %>%
    dplyr::mutate(searchdist = stringdist::stringdist(
      stringr::str_to_lower(.data[[column]]),
      stringr::str_to_lower(searchterm),
      method = "jw",
      p = 0.1
    )) %>%
    dplyr::arrange(searchdist, .data[[tie_breaker]])

  near_matches <- sum(ranked$searchdist < SEARCH_NEAR_MATCH, na.rm = TRUE)
  utils::head(ranked, max(near_matches, SEARCH_MIN_RESULTS))
}


#' Shape matches as one row with a column per matched value
#'
#' Each column holds the matching rows for that value. This is the response of
#' the /search routes unless the caller asks for flat rows (`helper=FALSE`,
#' `tree=TRUE`).
#'
#' @param matches Result of `rank_search_matches()`.
#' @param column Name of the column holding the searchable value.
#' @return One-row tibble.
#' @export
nest_search_matches <- function(matches, column = "result") {
  matches %>%
    tidyr::nest(.by = dplyr::all_of(column), .key = "values") %>%
    tidyr::pivot_wider(
      id_cols = dplyr::everything(),
      names_from = dplyr::all_of(column),
      values_from = "values"
    )
}
