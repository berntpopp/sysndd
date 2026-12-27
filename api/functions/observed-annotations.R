# functions/observed-annotations.R
#### Which phenotype and variation annotations count as observed.
####
#### A curator records each term with a modifier from `modifier_list`. "present",
#### "variable" and "rare" all state that the feature occurs in the disorder.
#### "absent" states that it does not, and "uncertain" makes no claim, so neither
#### may add to a count of entities that show the feature.
####
#### The phenotype correlation deliberately keeps "present" only; see
#### generate_phenotype_correlations().
####
#### Dependencies: dplyr, stringr

OBSERVED_MODIFIER_NAMES <- c("present", "variable", "rare")


#' Ids of the modifiers that state a term was observed
#'
#' Looked up by name, because the ids are only keys of an editable vocabulary.
#'
#' @param pool Database pool connection.
#' @return Integer vector of modifier ids.
#' @export
observed_modifier_ids <- function(pool) {
  modifiers <- pool %>%
    dplyr::tbl("modifier_list") %>%
    dplyr::select(modifier_id, modifier_name) %>%
    dplyr::collect()
  ids <- modifiers$modifier_id[tolower(modifiers$modifier_name) %in% OBSERVED_MODIFIER_NAMES]
  if (length(ids) == 0L) {
    stop("modifier_list defines none of: ", paste(OBSERVED_MODIFIER_NAMES, collapse = ", "))
  }
  as.integer(ids)
}


#' Keep observed annotations and split off their modifier
#'
#' @param annotations Tibble with one annotation per row.
#' @param column Name of the "<modifier_id>-<term_id>" column.
#' @param term_column Name of the column to add with the bare term id.
#' @param modifier_ids Modifier ids to keep, see `observed_modifier_ids()`.
#' @return The kept rows with `term_column`; an entity that carries a term with
#'   two modifiers appears once per term.
#' @export
keep_observed_annotations <- function(annotations, column, term_column, modifier_ids) {
  tagged <- annotations[[column]]
  modifier <- suppressWarnings(as.integer(stringr::str_extract(tagged, "^[0-9]+(?=-)")))
  annotations[[term_column]] <- stringr::str_remove(tagged, "^[0-9]+-")
  annotations[modifier %in% modifier_ids, , drop = FALSE] %>%
    dplyr::distinct(entity_id, .data[[term_column]], .keep_all = TRUE)
}
