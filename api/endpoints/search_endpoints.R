# api/endpoints/search_endpoints.R
#
# This file contains all search-related endpoints, extracted from the original
# sysndd_plumber.R. It follows the Google R Style Guide conventions
# where possible.

## -------------------------------------------------------------------##
## Search endpoints
## -------------------------------------------------------------------##

#* Search Entity View by Multiple Columns
#*
#* Allows searching the entity_view by entity_id, hgnc_id, symbol, disease_ontology,
#* etc., possibly using fuzzy matching (stringdist).
#*
#* # `Details`
#* If there's a near-perfect match, it returns that. Otherwise returns
#* the top matches, up to 10 by default.
#*
#* # `Return`
#* A set of search results with metadata about the match distance, etc.
#*
#* @tag search
#* @serializer json list(na="string")
#*
#* @param searchterm The search query.
#* @param helper Logical controlling the output format.
#* @param limit:int Accepted for compatibility; has no effect.
#* @param offset:int Accepted for compatibility; has no effect.
#*
#* @get <searchterm>
function(searchterm, helper = TRUE, limit = 50, offset = 0) {
  helper <- as.logical(helper)
  searchterm <- URLdecode(searchterm) %>%
    str_squish()

  # Entities of the same gene or disease share values, so each value is ranked
  # once; repeats would crowd the other hits out of the result.
  matches <- pool %>%
    tbl("ndd_entity_view") %>%
    dplyr::select(
      entity_id,
      hgnc_id,
      symbol,
      disease_ontology_id_version,
      disease_ontology_name
    ) %>%
    arrange(entity_id) %>%
    collect() %>%
    mutate(entity = as.character(entity_id)) %>%
    pivot_longer(!entity_id, names_to = "search", values_to = "results") %>%
    mutate(search = str_replace(search, "entity", "entity_id")) %>%
    distinct(search, results, .keep_all = TRUE) %>%
    rank_search_matches(searchterm, column = "results")

  # An exact hit collapses to one row so the UI can open it directly; a bare
  # number only counts when it is an entity id.
  if (nrow(matches) > 0 && isTRUE(matches$searchdist[1] == 0) &&
    (is.na(suppressWarnings(as.integer(matches$results[1]))) ||
      matches$search[1] == "entity_id")) {
    matches <- slice_head(matches, n = 1)
  }

  page <- c(
    hgnc_id = "/Genes/", symbol = "/Genes/",
    disease_ontology_id_version = "/Ontology/", disease_ontology_name = "/Ontology/",
    entity_id = "/Entities/"
  )
  matches <- matches %>%
    mutate(link = paste0(
      page[search], vapply(results, URLencode, character(1), reserved = TRUE, USE.NAMES = FALSE)
    ))

  # The frontend (SearchView.vue, SearchBar.vue) reads the body as an array, so
  # there is no pagination envelope.
  if (helper) nest_search_matches(matches, "results") else matches
}


#* Search Disease Ontology by ID or Name
#*
#* Fuzzy matching search within the disease_ontology_set table.
#*
#* # `Details`
#* If tree=TRUE, format output for treeselect library. Otherwise
#* pivot wide if multiple results.
#*
#* @tag search
#* @serializer json list(na="string")
#*
#* @param searchterm The query string.
#* @param tree Logical controlling output format.
#* @param limit:int Accepted for compatibility; has no effect.
#* @param offset:int Accepted for compatibility; has no effect.
#*
#* @get ontology/<searchterm>
function(searchterm, tree = FALSE, limit = 50, offset = 0) {
  tree <- as.logical(tree)
  searchterm <- URLdecode(searchterm) %>%
    str_squish()

  matches <- pool %>%
    tbl("search_disease_ontology_set") %>%
    dplyr::filter(result %like% paste0("%", searchterm, "%")) %>%
    collect() %>%
    rank_search_matches(searchterm)

  # The curation forms read the body as an array, so there is no pagination
  # envelope.
  if (tree) {
    dplyr::select(
      matches,
      id = disease_ontology_id_version,
      label = result,
      disease_ontology_id,
      disease_ontology_name,
      search,
      searchdist
    )
  } else {
    nest_search_matches(matches)
  }
}


#* Search Gene by HGNC ID or Symbol
#*
#* Fuzzy search in the gene set (hgnc_id, symbol).
#*
#* # `Details`
#* If tree=TRUE, format as arrays for treeselect. Otherwise pivot wide.
#*
#* @tag search
#* @serializer json list(na="string")
#*
#* @param searchterm The query string.
#* @param tree Logical controlling output format.
#* @param limit:int Accepted for compatibility; has no effect.
#* @param offset:int Accepted for compatibility; has no effect.
#*
#* @get gene/<searchterm>
function(searchterm, tree = FALSE, limit = 50, offset = 0) {
  tree <- as.logical(tree)
  searchterm <- URLdecode(searchterm) %>%
    str_squish()

  matches <- pool %>%
    tbl("search_non_alt_loci_view") %>%
    dplyr::filter(result %like% paste0("%", searchterm, "%")) %>%
    collect() %>%
    rank_search_matches(searchterm)

  # The curation forms read the body as an array, so there is no pagination
  # envelope.
  if (tree) {
    dplyr::select(
      matches,
      id = hgnc_id,
      label = result,
      symbol,
      name,
      search,
      searchdist
    )
  } else {
    nest_search_matches(matches)
  }
}


#* Search Mode of Inheritance by Term Name or Term
#*
#* Fuzzy matching in mode_of_inheritance_list.
#*
#* # `Details`
#* If tree=TRUE, arrays for treeselect. Otherwise pivot wide.
#*
#* @tag search
#* @serializer json list(na="string")
#*
#* @param searchterm The query string.
#* @param tree Logical controlling output format.
#* @param limit:int Accepted for compatibility; has no effect.
#* @param offset:int Accepted for compatibility; has no effect.
#*
#* @get inheritance/<searchterm>
function(searchterm, tree = FALSE, limit = 50, offset = 0) {
  tree <- as.logical(tree)
  searchterm <- URLdecode(searchterm) %>%
    str_squish()

  # Read from the table: search_mode_of_inheritance_list_view only exists in
  # databases set up with the legacy scripts, no migration creates it.
  terms <- pool %>%
    tbl("mode_of_inheritance_list") %>%
    dplyr::filter(is_active != 0) %>%
    dplyr::select(
      hpo_mode_of_inheritance_term,
      hpo_mode_of_inheritance_term_name,
      inheritance_filter,
      hpo_mode_of_inheritance_term_definition,
      sort
    ) %>%
    collect()
  matches <- bind_rows(
    mutate(terms, result = hpo_mode_of_inheritance_term, search = "hpo_mode_of_inheritance_term"),
    mutate(terms, result = hpo_mode_of_inheritance_term_name, search = "hpo_mode_of_inheritance_term_name")
  ) %>%
    dplyr::filter(str_detect(str_to_lower(result), fixed(str_to_lower(searchterm)))) %>%
    rank_search_matches(searchterm, tie_breaker = "sort")

  # The curation forms read the body as an array, so there is no pagination
  # envelope.
  if (tree) {
    dplyr::select(
      matches,
      id = hpo_mode_of_inheritance_term,
      label = result,
      search,
      searchdist
    )
  } else {
    nest_search_matches(matches)
  }
}
