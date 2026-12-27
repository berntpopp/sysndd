# functions/entity-helpers.R
#### Entity/gene data transformation helpers (nest_gene_tibble,
#### nest_pubtator_gene_tibble, vario_filter_expression, get_entity_ids_by_vario)
#### Split from helper-functions.R in v11.0 phase D2.
####
#### Dependencies (loaded by start_sysndd_api.R):
####   dplyr, tidyr, core/errors.R, observed-annotations.R


#' Nest the gene tibble
#'
#' @description
#' This function organizes data in a tibble by nesting it into groups, making it
#' easier to analyze or manipulate the data.
#' It performs the following operations:
#' 1. Remembers the initial sorting of the tibble by selecting columns 'symbol',
#'    'hgnc_id', and 'entities_count', retaining only unique rows.
#' 2. Nests the tibble by columns 'symbol', 'hgnc_id', and 'entities_count',
#'    assigning the key "entities" to the nested data frame.
#' 3. Removes grouping and arranges the nested tibble by the 'symbol' column,
#'    using the initial sorting as the level order.
#' 4. Returns the nested tibble.
#'
#' @param tibble A tibble to be nested.
#'
#' @return A nested tibble.
#'
#' @examples
#' # Prepare example tibble
#' example_tibble <- tibble(
#'   symbol = c("A", "B", "C"),
#'   hgnc_id = c(1, 2, 3),
#'   entities_count = c(5, 3, 2)
#' )
#'
#' # Nest the example tibble
#' nest_gene_tibble(example_tibble)
#'
#' @seealso
#' Based on: \url{https://xiaolianglin.com/}
#'
#' @export
nest_gene_tibble <- function(tibble) {
  # remember the initial sorting
  initial_sort <- tibble %>%
    dplyr::select(symbol, hgnc_id, entities_count) %>%
    unique()

  # nest then re-apply the sorting
  nested_tibble <- tibble %>%
    tidyr::nest(.by = c(symbol, hgnc_id, entities_count), .key = "entities") %>%
    arrange(factor(symbol, levels = initial_sort$symbol))

  return(nested_tibble)
}


#' Nest PubTator Gene Tibble
#'
#' @description
#' Groups a PubTator data frame by gene-related columns (e.g. `gene_name`,
#' `gene_symbol`, `hgnc_id`, `gene_normalized_id`). Then creates two
#' nested list-columns:
#' \itemize{
#'   \item \strong{publications:} pmid, doi, title, journal, date, score, text_hl
#'   \item \strong{entities:} entity_id, disease_ontology_id_version, disease_ontology_name,
#'       hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name,
#'       inheritance_filter, ndd_phenotype, ndd_phenotype_word, entry_date, category, category_id
#' }
#'
#' @param df A data frame (tibble) containing:
#' \itemize{
#'   \item \code{gene_name}, \code{gene_symbol}, \code{hgnc_id}, \code{gene_normalized_id}
#'   \item \code{pmid}, \code{doi}, \code{title}, \code{journal}, \code{date}, \code{score}, \code{text_hl}
#'   \item \code{entity_id}, \code{disease_ontology_id_version}, \code{disease_ontology_name},
#'         \code{hpo_mode_of_inheritance_term}, etc.
#' }
#'
#' @return A \strong{nested tibble} with one row per gene, plus two new list-columns:
#'   \code{publications} and \code{entities}.
#'
#' @examples
#' # Suppose `df_pubtator` has all required columns:
#' # nest_pubtator_gene_tibble(df_pubtator)
#'
#' @export
nest_pubtator_gene_tibble <- function(df) {
  df %>%
    dplyr::group_by(
      gene_name,
      gene_symbol,
      hgnc_id,
      gene_normalized_id
    ) %>%
    tidyr::nest(
      publications = c(
        pmid, doi, title, journal, date, score, text_hl
      ),
      entities = c(
        entity_id, disease_ontology_id_version, disease_ontology_name,
        hpo_mode_of_inheritance_term, hpo_mode_of_inheritance_term_name,
        inheritance_filter, ndd_phenotype, ndd_phenotype_word,
        entry_date, category, category_id
      )
    ) %>%
    dplyr::ungroup()
}


#' Translate a filter clause on variation terms into an entity_id condition
#'
#' @description
#' `vario_id` (and its older name `modifier_variant_id`) can be filtered on the
#' entity list, but the terms live in a join table and not in the entity view.
#' `generate_filter_expressions()` calls this for such a clause; the result is
#' ordinary filter source, so the clause also works inside or() and not().
#'
#' @param clause Clause node from `parse_filter_string()`: `any()` and
#'   `equals()` keep entities with at least one of the terms, `all()` those that
#'   carry every one of them (#709).
#' @param pool Database pool connection.
#'
#' @return R source of a condition on entity_id.
#'
#' @export
vario_filter_expression <- function(clause, pool) {
  if (!clause$op %in% c("any", "all", "equals")) {
    stop_for_bad_request(sprintf(
      "Column '%s' supports any(), all() and equals()", clause$column
    ))
  }
  entity_ids <- get_entity_ids_by_vario(clause$values, pool, match_all = clause$op == "all")
  if (length(entity_ids) == 0L) {
    return("FALSE")
  }
  sprintf("entity_id %%in%% c(%s)", paste(as.integer(entity_ids), collapse = ", "))
}


#' Get entity IDs that have specified variation ontology terms
#'
#' @description
#' Queries the database to find all entity_ids that have at least one of the
#' specified vario_ids (or, with `match_all = TRUE`, every one of them) in their
#' primary review's variation ontology connections.
#' Uses ndd_review_variant_connect_view, which already filters for the approved
#' primary review and active rows, and skips terms recorded as absent or
#' uncertain, so the list agrees with the variant count endpoint.
#'
#' @param vario_ids Character vector of vario_id values to filter by.
#' @param pool Database pool connection.
#' @param match_all If TRUE, an entity must carry every vario_id (filter all()).
#'
#' @return Integer vector of entity_ids that match the variant filter.
#'
#' @examples
#' \dontrun{
#' entity_ids <- get_entity_ids_by_vario(c("VariO:0001", "VariO:0002"), pool)
#' }
#'
#' @export
get_entity_ids_by_vario <- function(vario_ids, pool, match_all = FALSE) {
  vario_ids <- unique(vario_ids)
  if (length(vario_ids) == 0) {
    return(integer(0))
  }

  counted_modifiers <- observed_modifier_ids(pool)
  entity_terms <- pool %>%
    tbl("ndd_review_variant_connect_view") %>%
    dplyr::filter(vario_id %in% !!vario_ids, modifier_id %in% !!counted_modifiers) %>%
    dplyr::select(entity_id, vario_id) %>%
    distinct() %>%
    collect()

  if (match_all) {
    entity_terms <- entity_terms %>%
      dplyr::group_by(entity_id) %>%
      dplyr::filter(dplyr::n_distinct(vario_id) == length(vario_ids)) %>%
      dplyr::ungroup()
  }

  unique(entity_terms$entity_id)
}
