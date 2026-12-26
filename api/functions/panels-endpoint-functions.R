# functions/panels-endpoint-functions.R
#### This file holds panels-domain endpoint functions, split out of
#### endpoint-functions.R (#346 Wave 4 Task 6).


#' Generate panels list
#'
#' @description
#' This function generates a panels list based on the input parameters. It
#' retrieves data from the database, filters and restructures it, computes
#' cursor pagination information, and execution time.
#'
#' @param sort Character string specifying the sorting order.
#' @param filter Character string specifying the filter to apply.
#' @param fields Character string specifying the fields to select.
#' @param page_after Numeric value indicating the cursor position.
#' @param page_size Character string specifying the number of items per page.
#' @param max_category Logical value indicating whether to use the max category.
#'
#' @return A list containing links, meta, fields, and data related to the panels
#' list generated.
#'
#' @export
generate_panels_list <- function(
  sort = "symbol",
  filter = "equals(category,'Definitive'),any(inheritance_filter,'Autosomal dominant','Autosomal recessive','X-linked','Other')", # nolint: line_length_linter
  fields = "category,inheritance,symbol,hgnc_id,entrez_id,ensembl_gene_id,ucsc_id,bed_hg19,bed_hg38", # nolint: line_length_linter
  `page_after` = 0,
  `page_size` = "all",
  max_category = TRUE
) {
  # set start time
  start_time <- Sys.time()

  # get allowed values for category
  entity_status_categories_list <- pool %>%
    tbl("ndd_entity_status_categories_list") %>%
    dplyr::select(category) %>%
    collect()

  # get allowed values for inheritance
  mode_of_inheritance_list <- pool %>%
    tbl("mode_of_inheritance_list") %>%
    dplyr::filter(is_active) %>%
    dplyr::select(inheritance_filter) %>%
    collect() %>%
    unique()

  # if max_category is true replace category in filter
  # (skipping an existing max_category, so the filter echoed in links can be followed)
  if (max_category) {
    filter <- str_replace(
      filter,
      "(?<!max_)category",
      "max_category"
    )
  }

  # replace "All" with respective allowed values
  filter <- str_replace(
    filter,
    "category,'All'",
    paste0(
      "category,",
      str_c(entity_status_categories_list$category,
        collapse = ","
      )
    )
  ) %>%
    str_replace(
      "category,All",
      paste0(
        "category,",
        str_c(entity_status_categories_list$category,
          collapse = ","
        )
      )
    ) %>%
    str_replace(
      "inheritance_filter,'All'",
      paste0(
        "inheritance_filter,",
        str_c(mode_of_inheritance_list$inheritance_filter,
          collapse = ","
        )
      )
    ) %>%
    str_replace(
      "inheritance_filter,All",
      paste0(
        "inheritance_filter,",
        str_c(mode_of_inheritance_list$inheritance_filter,
          collapse = ","
        )
      )
    )

  # generate sort expression based on sort input
  sort_exprs <- generate_sort_expressions(sort, unique_id = "symbol")

  # generate filter expression based on filter input
  filter_exprs <- generate_filter_expressions(filter)

  # Generate field metadata for display
  # Manual specification used for panels endpoint to ensure consistent UI behavior
  # All fields treated as sortable text for simplicity
  fields_tibble <- as_tibble(str_split(fields, ",")[[1]]) %>%
    dplyr::select(key = value) %>%
    mutate(label = field_key_label(key)) %>%
    mutate(sortable = "true") %>%
    mutate(class = "text-left") %>%
    mutate(sortByFormatted = "true") %>%
    mutate(filterByFormatted = "true")

  # get the category table to compute the max category term
  status_categories_list <- pool %>%
    tbl("ndd_entity_status_categories_list") %>%
    collect() %>%
    dplyr::select(category_id, max_category = category)

  # join entity_view and non_alt_loci_set tables
  sysndd_db_ndd_entity_view <- pool %>%
    tbl("ndd_entity_view") %>%
    dplyr::filter(ndd_phenotype == 1) %>%
    dplyr::select(hgnc_id,
      symbol,
      inheritance = hpo_mode_of_inheritance_term_name,
      inheritance_filter,
      category,
      category_id
    ) %>%
    collect() %>%
    # following section computes the max category for a gene
    group_by(symbol) %>%
    mutate(category_id = min(category_id)) %>%
    ungroup() %>%
    left_join(status_categories_list, by = c("category_id")) %>%
    dplyr::select(-category_id) %>%
    # max_category=TRUE: keep only the gene's top-category entities, so the
    # entity-level inheritance filter cannot match a lower-category entity
    # (e.g. a Refuted AR entity of a gene that is Definitive only for AD).
    # max_category=FALSE: the max_category column is not needed.
    {
      if (max_category) {
        dplyr::filter(., .data$category == .data$max_category)
      } else {
        dplyr::select(., -max_category)
      }
    }

  sysndd_db_non_alt_loci_set <- pool %>%
    tbl("non_alt_loci_set") %>%
    dplyr::select(hgnc_id, entrez_id, ensembl_gene_id, ucsc_id, bed_hg19, bed_hg38) %>%
    collect()

  sysndd_db_disease_genes <- sysndd_db_ndd_entity_view %>%
    left_join(sysndd_db_non_alt_loci_set, by = c("hgnc_id"))

  sort_rows <- function(rows) apply_sort_expressions(rows, sort_exprs)
  one_row_per_gene <- function(rows) {
    rows %>%
      dplyr::select(-inheritance_filter) %>%
      # When max_category=TRUE, replace category column with max_category
      # This ensures arrange, mutate, and output use the max category per gene
      {
        if (max_category) {
          dplyr::select(., -category) %>%
            rename(category = max_category)
        } else {
          .
        }
      } %>%
      unique() %>%
      arrange(symbol, category, inheritance) %>%
      group_by(symbol) %>%
      mutate(inheritance = str_c(unique(inheritance), collapse = "; ")) %>%
      mutate(category = str_c(unique(category), collapse = "; ")) %>%
      ungroup() %>%
      unique()
  }

  disease_genes_filter <- sysndd_db_disease_genes %>%
    apply_filter_expressions(filter_exprs) %>%
    one_row_per_gene() %>%
    sort_rows()
  page_after <- resolve_page_after(
    disease_genes_filter, page_after, "symbol", one_row_per_gene(sysndd_db_disease_genes), sort_rows, page_size
  )

  # select fields from table based on input using
  # the helper function "select_tibble_fields"
  sysndd_db_disease_genes_panel <- select_tibble_fields(
    disease_genes_filter,
    fields,
    "symbol"
  )

  # use the helper generate_cursor_pag_inf to
  # generate cursor pagination information from a tibble
  disease_genes_panel_pag_inf <- generate_cursor_pag_inf(
    sysndd_db_disease_genes_panel,
    `page_size`,
    `page_after`,
    "symbol"
  )

  # compute execution time
  end_time <- Sys.time()
  execution_time <- as.character(paste0(
    round(end_time - start_time, 2),
    " secs"
  ))

  # add columns to the meta information from
  # generate_cursor_pag_inf function return
  meta <- disease_genes_panel_pag_inf$meta %>%
    add_column(as_tibble(list(
      "sort" = sort,
      "filter" = filter,
      "fields" = fields,
      "executionTime" = execution_time
    )))

  # add host, port and other information to links from the
  # link information from generate_cursor_pag_inf function return
  links <- build_cursor_links(
    disease_genes_panel_pag_inf$links, "/panels/browse", sort, filter, fields
  )

  # generate object to return
  return_list <- list(
    links = links,
    meta = meta,
    fields = fields_tibble,
    data = disease_genes_panel_pag_inf$data
  )

  # return the list
  return(return_list)
}
