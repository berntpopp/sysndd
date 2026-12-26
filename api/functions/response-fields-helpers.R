# functions/response-fields-helpers.R
#### Field selection, cursor pagination, and field-spec helpers
#### (select_tibble_fields, generate_cursor_pag_inf, field_key_label, generate_tibble_fspec)
#### Split from response-helpers.R in WP8 (#401, part of #346).
####
#### Dependencies (loaded by start_sysndd_api.R):
####   dplyr, tidyr, tibble, stringr
####   core/errors.R (stop_for_bad_request, used by select_tibble_fields)


#' Select requested fields from a tibble
#'
#' @description
#' This function selects the requested fields from a given tibble. It ensures
#' that the unique_id column is included in the output, even if it was not
#' explicitly requested.
#'
#' @param selection_tibble A tibble containing the data to be filtered.
#' @param fields_requested A character string containing the fields to be
#'   selected, separated by commas. If an empty string is provided, all fields
#'   will be selected.
#' @param unique_id A character string specifying the unique identifier column
#'   name (default: "entity_id").
#'
#' @return
#' A tibble containing only the requested fields.
#'
#' @examples
#' data <- tibble(a = 1:5, b = letters[1:5], entity_id = 101:105)
#' select_tibble_fields(data, "a,b")
#' select_tibble_fields(data, "")
#'
#' @export
#' @seealso
#' For more information on working with tibbles in R, see the following resource:
#' \url{https://tibble.tidyverse.org/}
select_tibble_fields <- function(
  selection_tibble,
  fields_requested,
  unique_id = "entity_id"
) {
  if (length(fields_requested) > 1L) {
    stop_for_bad_request("The fields parameter may be given only once")
  }

  # get column names from selection_tibble
  tibble_colnames <- colnames(selection_tibble)

  # check if fields_requested is empty string,
  # if so assign tibble_colnames to it, else
  # split the fields_requested input by comma
  if (fields_requested != "") {
    fields_requested <- str_split(str_replace_all(
      fields_requested, fixed(" "), ""
    ), ",")[[1]]
  } else {
    fields_requested <- tibble_colnames
  }

  # check if unique_id variable is in the column names,
  # if not prepend to the list for unique sorting
  if (!(unique_id %in% fields_requested)) {
    fields_requested <- append(fields_requested, unique_id, after = 0)
    fields_requested <- Filter(function(x) !identical("", x), fields_requested)
  }

  # check if requested column names exist in tibble, if error
  if (all(fields_requested %in% tibble_colnames)) {
    selection_tibble <- selection_tibble %>%
      dplyr::select(all_of(fields_requested))
  } else {
    # A request for fields the queried view/tibble does not expose is a client
    # error (400), not a server fault (500). With mount_endpoints.R now routing
    # every sub-router through errorHandler, this error_400 maps to a proper
    # 400 + problem+json. Name the offending columns so a frontend/view schema
    # mismatch is debuggable.
    missing_fields <- setdiff(fields_requested, tibble_colnames)
    stop_for_bad_request(sprintf(
      "Some requested fields are not in the column names: %s",
      paste(missing_fields, collapse = ", ")
    ))
  }
  return(selection_tibble)
}


#' Is this cursor the start of the list?
#'
#' Clients send 0 (or leave the parameter empty) to ask for the first page.
#' @noRd
.is_first_page_cursor <- function(page_after) {
  if (length(page_after) > 1L) {
    stop_for_bad_request("The page_after parameter may be given only once")
  }
  length(page_after) == 0L || as.character(page_after[[1]]) %in% c("0", "")
}


# Rows whose identifier equals the cursor. Numeric identifiers are compared as
# numbers, because the cursor arrives as text. A row without an identifier (a
# comparison entry with no current HGNC symbol) has the cursor "NA".
.cursor_rows <- function(ids, page_after) {
  if (identical(as.character(page_after[[1]]), "NA")) {
    return(which(is.na(ids)))
  }
  if (is.numeric(ids)) {
    page_after <- suppressWarnings(as.numeric(page_after))
  }
  which(ids == page_after)
}


#' Keep a cursor usable when its row no longer matches the filter
#'
#' @description
#' `page_after` names the last row the client has seen. That row can drop out of
#' the result between two requests, because the client changed the filter or the
#' record was edited. This returns the cursor of the page that contains the
#' place in the sort order where the row used to be (the last page if it was
#' behind every remaining row).
#'
#' The cursor lies on a page boundary, so a client that keeps its cursor while
#' it narrows the filter sees a full page and can page back to the rest. The
#' page ends after the old place, so a client that follows `next` links may see
#' some rows twice but always moves forward and reaches the end. Restarting at
#' page 1 instead would send it round in circles.
#'
#' A cursor that is not in `source` either is returned unchanged;
#' `generate_cursor_pag_inf()` rejects it.
#'
#' @param rows The filtered, sorted tibble with one row per listed item, before
#'   columns are dropped. A list that nests rows (entities per gene) has to
#'   reduce them first, or the page boundary is computed in the wrong unit.
#' @param page_after The cursor sent by the client.
#' @param pagination_identifier Identifier column of `rows` and `source`.
#' @param source The unfiltered table (tibble or lazy).
#' @param sort_fn Function that sorts a tibble the way `rows` is sorted.
#' @param page_size The page size sent by the client.
#'
#' @return An identifier in `rows`, 0 for the first page, or `page_after`
#'   unchanged.
#' @export
resolve_page_after <- function(rows, page_after, pagination_identifier, source, sort_fn, page_size) {
  if (identical(as.character(page_size), "all") ||
    .is_first_page_cursor(page_after) ||
    length(.cursor_rows(rows[[pagination_identifier]], page_after)) > 0L) {
    return(page_after)
  }
  cursor <- page_after[[1]]
  cursor_row <- source %>%
    dplyr::filter(!!rlang::sym(pagination_identifier) == !!cursor) %>%
    dplyr::collect()
  # MySQL compares more loosely than R (case, "57abc" = 57), so check again.
  if (length(.cursor_rows(cursor_row[[pagination_identifier]], cursor)) == 0L) {
    return(page_after)
  }

  ids <- sort_fn(dplyr::bind_rows(rows, cursor_row))[[pagination_identifier]]
  rows_before <- .cursor_rows(ids, cursor)[1] - 1L
  page_size <- parse_page_size(page_size)
  page <- min(rows_before %/% page_size, max(nrow(rows) - 1L, 0L) %/% page_size)
  if (page == 0L) 0 else rows[[pagination_identifier]][page * page_size]
}


#' Generate cursor pagination information from a tibble
#'
#' @description
#' This function generates cursor-based pagination information from a tibble,
#' providing the requested page and pagination links. It also includes metadata
#' about the pagination state.
#'
#' @param pagination_tibble A tibble containing the data to be paginated.
#' @param page_size A character or numeric value specifying the number of rows
#'   per page. Use "all" for all rows in a single page (default: "all").
#' @param page_after The identifier of the row to start the page after; 0 for
#'   the first page (default: 0).
#' @param pagination_identifier A character string specifying the unique
#'   identifier column name (default: "entity_id").
#'
#' @return
#' A list containing three elements:
#' - links: a tibble with URLs for the previous, self, next, and last pages.
#' - meta: a tibble with pagination metadata, including the page size, current
#'   page number, total pages, previous, current, and next item IDs, and total
#'   items.
#' - data: a tibble containing the requested page data.
#' Stops with a 400 for a page size that is not a positive integer or "all", and
#' for a cursor that is not in the table (see [resolve_page_after()]).
#'
#' @examples
#' data <- tibble(a = 1:10, b = letters[1:10], entity_id = 101:110)
#' generate_cursor_pag_inf(data, 5)
#' generate_cursor_pag_inf(data, 3, 104)
#'
#' @export
#' @seealso
#' For more information on cursor-based pagination, see the following resource:
#' \url{https://www.sitepoint.com/paginating-real-time-data-cursor-based-pagination/}
generate_cursor_pag_inf <- function(
  pagination_tibble,
  page_size = "all",
  page_after = 0,
  pagination_identifier = "entity_id"
) {
  total_rows <- nrow(pagination_tibble)
  ids <- pagination_tibble[[pagination_identifier]]

  if (identical(as.character(page_size), "all")) {
    page_after <- 0
    max_export <- if (exists("EXPORT_MAX_ROWS")) EXPORT_MAX_ROWS else 10000L
    page_size <- min(total_rows, max_export)
    page_count <- if (page_size > 0) ceiling(total_rows / page_size) else 0
  } else {
    page_size <- parse_page_size(page_size)
    page_count <- ceiling(total_rows / page_size)
  }

  # Row number of the cursor. The first page has none; row 0 makes the window
  # and cursor arithmetic below the same on every page.
  if (.is_first_page_cursor(page_after)) {
    page_after <- 0
    cursor_row <- 0
  } else {
    cursor_row <- .cursor_rows(ids, page_after)
    if (length(cursor_row) == 0L) {
      stop_for_bad_request(sprintf(
        "Unknown page_after cursor '%s'. Request the first page (page_after=0) to start again.",
        page_after
      ))
    }
    cursor_row <- max(cursor_row)
  }

  # nextItemID is the id of the LAST row shown on this page, because the next
  # page starts strictly after its cursor. The final page has no next cursor,
  # also when the total is an exact multiple of the page size.
  end_row <- cursor_row + page_size
  next_id <- if (end_row < total_rows) ids[end_row] else NULL
  prev_id <- if (cursor_row == 0) {
    NULL
  } else if (cursor_row > page_size) {
    ids[cursor_row - page_size]
  } else {
    0 # the previous page is the first one
  }
  last_id <- if (page_count > 1) ids[page_size * (page_count - 1)] else NULL

  page_link <- function(id) {
    if (is.null(id)) "null" else paste0("&page_after=", id, "&page_size=", page_size)
  }
  links <- tibble::as_tibble(list(
    "prev" = page_link(prev_id),
    "self" = page_link(page_after),
    "next" = page_link(next_id),
    "last" = page_link(last_id)
  ))

  meta <- tibble::as_tibble(list(
    "perPage" = page_size,
    "currentPage" = ceiling((cursor_row + 1) / page_size),
    "totalPages" = page_count,
    "prevItemID" = prev_id %||% "null",
    "currentItemID" = page_after,
    "nextItemID" = next_id %||% "null",
    "lastItemID" = last_id %||% "null",
    "totalItems" = total_rows
  ))

  data <- pagination_tibble %>%
    dplyr::filter(dplyr::row_number() > cursor_row & dplyr::row_number() <= end_row)

  list(links = links, meta = meta, data = data)
}


#' Read a page size given as a positive whole number
#'
#' @param page_size Character or numeric page size, not "all".
#' @return Integer page size; stops with a 400 for anything else.
#' @export
parse_page_size <- function(page_size) {
  size <- if (length(page_size) == 1L && grepl("^[0-9]+$", trimws(page_size))) {
    suppressWarnings(as.integer(page_size))
  } else {
    NA_integer_
  }
  if (is.na(size) || size < 1L) {
    stop_for_bad_request("page_size must be a positive whole number or 'all'")
  }
  size
}


#' Build a display label from a field key
#'
#' @description
#' Sentence-cases a snake_case key and restores the acronyms a reader expects
#' ("hgnc_id" -> "HGNC ID", "fdr_bh" -> "FDR BH"), so table headers built from
#' keys do not read "Hgnc id".
#'
#' @param key Character vector of field keys.
#'
#' @return Character vector of labels, same length as `key`.
#'
#' @examples
#' field_key_label(c("hgnc_id", "ucsc_id", "pmid", "symbol"))
#'
#' @export
field_key_label <- function(key) {
  label <- stringr::str_to_sentence(stringr::str_replace_all(key, "_", " "))
  acronyms <- c(
    "bed", "bh", "doi", "fdr", "hgnc", "hpo", "id", "mondo", "ndd", "npmi",
    "omim", "pmid", "ucsc", "url"
  )
  stringr::str_replace_all(
    label,
    stringr::regex(paste0("\\b(", paste(acronyms, collapse = "|"), ")\\b"), ignore_case = TRUE),
    toupper
  )
}


#' Generate field specifications from a tibble
#'
#' @description
#' This function generates field specifications from a tibble,
#' based on the given input. It includes information about the fields,
#' such as whether they are filterable, selectable, multi-selectable,
#' sortable, and their display labels.
#'
#' @param field_tibble A tibble containing the data for generating field specs.
#' @param fspecInput A character string specifying the fields to include in the
#'   output. If empty, all fields in the tibble are included (default: "").
#'
#' @return
#' A list containing one element:
#' - fspec: a tibble containing the generated field specifications.
#'
#' @examples
#' data <- tibble(a = 1:10, b = letters[1:10], entity_id = 101:110)
#' generate_tibble_fspec(data, "a,entity_id")
#'
#' @export
generate_tibble_fspec <- function(field_tibble, fspecInput) {
  if (length(fspecInput) > 1L) {
    stop_for_bad_request("The fspec parameter may be given only once")
  }

  # get column names from field_tibble
  tibble_colnames <- colnames(field_tibble)

  # check if fspecInput is empty string,
  # if so assign tibble_colnames to it, else
  # split the fields_requested input by comma
  if (fspecInput != "") {
    fspecInput <- str_split(str_replace_all(
      fspecInput, fixed(" "), ""
    ), ",")[[1]]
  } else {
    fspecInput <- tibble_colnames
  }

  # Distinct values per requested column. Each column is read on its own: a long
  # pivot of the whole table would copy every value of every column, including
  # the ones nobody asked for. A table without rows has no field specs.
  keys <- if (nrow(field_tibble) > 0) intersect(fspecInput, tibble_colnames) else character(0)
  select_options <- lapply(keys, function(key) {
    sort(unique(as.character(field_tibble[[key]])), method = "radix", na.last = TRUE)
  })

  # generate fields object
  fields_values <- tibble::tibble(key = keys, selectOptions = select_options) %>%
    mutate(count = lengths(selectOptions)) %>%
    mutate(filterable = case_when(
      count > 10 ~ TRUE,
      count <= 10 ~ FALSE,
    )) %>%
    mutate(multi_selectable = case_when(
      count <= 10 & count > 2 ~ TRUE,
      TRUE ~ FALSE,
    )) %>%
    mutate(selectable = case_when(
      count <= 2 ~ TRUE,
      TRUE ~ FALSE,
    )) %>%
    mutate(selectOptions = case_when(
      count > 10 ~ list("null"),
      count <= 10 ~ selectOptions,
    )) %>%
    mutate(sortDirection = "asc") %>%
    mutate(sortable = TRUE) %>%
    mutate(class = "text-left") %>%
    mutate(label = field_key_label(key)) %>%
    {
      if ("details" %in% fspecInput) {
        add_row(.,
          key = "details",
          selectOptions = NULL,
          filterable = FALSE,
          selectable = FALSE,
          multi_selectable = FALSE,
          sortable = FALSE,
          sortDirection = "asc",
          class = "text-center",
          label = "Details"
        )
      } else {
        .
      }
    }

  # generate return list
  return_data <- list(fspec = fields_values)

  return(return_data)
}


#' Merge filtered-set distinct counts into a global fspec as `count_filtered`
#'
#' @description
#' Faceted table column tooltips display "<count_filtered>/<count>": the number
#' of distinct values surviving the active filter over the total number of
#' distinct values. `count` is taken from the fspec computed on the global
#' (unfiltered) tibble; `count_filtered` is taken from the fspec computed on the
#' post-filter tibble and joined back **by key** (never positionally), so a
#' column whose rows are entirely removed by the filter coalesces to 0 instead
#' of misaligning the columns. This is the single source of truth for the
#' global-vs-filtered fspec merge shared by the entity, gene, phenotype,
#' variant, and comparisons table endpoints.
#'
#' @param global_fspec An fspec object (`list(fspec = <tibble>)`) from
#'   [generate_tibble_fspec()] / `generate_tibble_fspec_mem()` computed on the
#'   global (unfiltered) tibble; its `count` column is preserved as the total.
#' @param filtered_fspec An fspec object from the same helpers computed on the
#'   filtered tibble; its `count` column becomes `count_filtered`.
#'
#' @return `global_fspec` with an integer `count_filtered` column added to
#'   `global_fspec$fspec`.
#'
#' @examples
#' g <- generate_tibble_fspec(tibble::tibble(a = c(1, 2, 3)), "a")
#' f <- generate_tibble_fspec(tibble::tibble(a = c(1, 2)), "a")
#' fspec_merge_filtered_counts(g, f)$fspec
#'
#' @export
fspec_merge_filtered_counts <- function(global_fspec, filtered_fspec) {
  global_fspec$fspec <- global_fspec$fspec %>%
    dplyr::left_join(
      filtered_fspec$fspec %>% dplyr::select(key, count_filtered = count),
      by = "key"
    ) %>%
    dplyr::mutate(count_filtered = dplyr::coalesce(count_filtered, 0L))

  global_fspec
}
