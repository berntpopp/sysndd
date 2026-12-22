# functions/pubtator-store.R
#### Database side of a PubTator cache update: read the cache state, write a
#### fetched update in one transaction. Never calls PubTator.

require(logger)

PUBTATOR_ANNOTATION_COLUMNS <- c(
  "pmid", "id", "text", "identifier", "type", "ncbi_homologene", "valid",
  "normalized", "database", "normalized_id", "biotype", "name", "accession"
)

#' Read what is cached for a query
#'
#' @param conn A live DBI connection.
#' @param q_hash Query hash.
#' @return List with `query_id` (NA when never cached), `cached_pages`,
#'   `known_keys`, and `unannotated_pmids`.
pubtator_read_cache_state <- function(conn, q_hash) {
  existing <- db_execute_query(
    "SELECT query_id, queried_page_number FROM pubtator_query_cache WHERE query_hash = ?",
    list(q_hash), conn = conn
  )
  if (nrow(existing) == 0) {
    return(list(query_id = NA_integer_, cached_pages = 0L,
                known_keys = character(), unannotated_pmids = integer()))
  }

  query_id <- existing$query_id[[1]]
  cached <- db_execute_query(
    "SELECT pmid, id FROM pubtator_search_cache WHERE query_id = ?",
    list(query_id), conn = conn
  )
  list(
    query_id = query_id,
    cached_pages = as.integer(existing$queried_page_number[[1]]),
    known_keys = unique(pubtator_result_key(cached$pmid, cached$id)),
    unannotated_pmids = pubtator_unannotated_rows(conn, query_id)$pmid |> unique()
  )
}

#' Cached publications of a query that have no annotation rows of their own
#'
#' Matches on `search_id`, not on `pmid`: annotations stored for another query,
#' or left behind by deleted search rows, do not annotate this query's rows.
#' @return Data frame `search_id`, `pmid`.
pubtator_unannotated_rows <- function(conn, query_id) {
  db_execute_query(
    "SELECT s.search_id, s.pmid
     FROM pubtator_search_cache s
     LEFT JOIN pubtator_annotation_cache a ON s.search_id = a.search_id
     WHERE s.query_id = ? AND s.pmid IS NOT NULL
       AND a.annotation_id IS NULL",
    list(query_id), conn = conn
  )
}

#' Flatten annotation documents into rows for `pubtator_annotation_cache`
#' @param docs Result of `pubtator_v3_data_from_pmids()` (may be NULL).
#' @return Data frame with `PUBTATOR_ANNOTATION_COLUMNS`.
pubtator_annotation_rows <- function(docs) {
  if (is.null(docs) || nrow(docs) == 0) {
    return(NULL)
  }
  flat <- flatten_pubtator_passages(docs)
  # Which columns PubTator sends depends on the annotation types in the batch.
  for (missing_col in setdiff(PUBTATOR_ANNOTATION_COLUMNS, names(flat))) {
    flat[[missing_col]] <- rep(NA_character_, nrow(flat))
  }
  limit <- function(x, width) substr(as.character(x), 1, width)
  flat |>
    dplyr::mutate(
      pmid = suppressWarnings(as.integer(pmid)),
      valid = as.integer(toupper(valid) %in% "TRUE"),
      id = limit(id, 100),
      text = limit(text, 500),
      identifier = limit(identifier, 255),
      ncbi_homologene = limit(ncbi_homologene, 50),
      normalized = limit(normalized, 100),
      database = limit(.data$database, 100),
      normalized_id = limit(normalized_id, 100),
      biotype = limit(biotype, 100),
      name = limit(name, 255),
      accession = limit(accession, 100)
    ) |>
    dplyr::filter(!is.na(pmid), !is.na(type)) |>
    dplyr::select(dplyr::all_of(PUBTATOR_ANNOTATION_COLUMNS))
}

#' Write a fetched PubTator update in one transaction
#'
#' @param conn A live DBI connection without an open transaction.
#' @param query,q_hash Query text and hash.
#' @param publications New search rows (`PUBTATOR_SEARCH_COLUMNS`).
#' @param annotations Result of `pubtator_annotation_rows()` (may be NULL).
#' @param complete_pages New watermark.
#' @param total_pages Pages available upstream.
#' @param replace Delete the query's cached rows first (hard refresh).
#' @return The `query_id`.
pubtator_store_update <- function(conn, query, q_hash, publications, annotations,
                                  complete_pages, total_pages, replace = FALSE) {
  DBI::dbWithTransaction(conn, {
    existing <- db_execute_query(
      "SELECT query_id FROM pubtator_query_cache WHERE query_hash = ? FOR UPDATE",
      list(q_hash), conn = conn
    )
    if (nrow(existing) == 0) {
      db_execute_statement(
        "INSERT INTO pubtator_query_cache
         (query_text, query_hash, total_page_number, queried_page_number, page_size)
         VALUES (?, ?, ?, ?, 10)",
        list(query, q_hash, total_pages, complete_pages), conn = conn
      )
      query_id <- db_execute_query("SELECT LAST_INSERT_ID() AS id", list(), conn = conn)$id[[1]]
    } else {
      query_id <- existing$query_id[[1]]
      db_execute_statement(
        "UPDATE pubtator_query_cache
         SET queried_page_number = ?, total_page_number = ? WHERE query_id = ?",
        list(complete_pages, total_pages, query_id), conn = conn
      )
      if (isTRUE(replace)) {
        # Annotations first: they are found through the search rows.
        db_execute_statement(
          "DELETE a FROM pubtator_annotation_cache a
           JOIN pubtator_search_cache s ON a.search_id = s.search_id
           WHERE s.query_id = ?",
          list(query_id), conn = conn
        )
        db_execute_statement(
          "DELETE FROM pubtator_search_cache WHERE query_id = ?",
          list(query_id), conn = conn
        )
      }
    }

    .pubtator_insert_publications(conn, query_id, publications)
    .pubtator_insert_annotations(conn, query_id, annotations)
    compute_pubtator_gene_symbols(query_id, conn = conn)
    query_id
  })
}

.pubtator_insert_publications <- function(conn, query_id, publications) {
  if (is.null(publications) || nrow(publications) == 0) {
    return(invisible(0L))
  }
  # Another run may have stored some of these while this one was fetching.
  cached <- db_execute_query(
    "SELECT pmid, id FROM pubtator_search_cache WHERE query_id = ?",
    list(query_id), conn = conn
  )
  is_known <- pubtator_result_key(publications$pmid, publications$id) %in%
    pubtator_result_key(cached$pmid, cached$id)
  rows <- publications[!is_known, , drop = FALSE]
  log_info("Inserting {nrow(rows)} publications")
  db_bulk_insert(conn, "pubtator_search_cache", data.frame(
    query_id = rep(query_id, nrow(rows)),
    id = rows$id,
    pmid = rows$pmid,
    doi = rows$doi,
    title = substr(rows$title, 1, 500),
    journal = substr(rows$journal, 1, 255),
    date = as.Date(rows$date, format = "%Y-%m-%d"),
    score = rows$score,
    text_hl = substr(rows$text_hl, 1, 5000),
    stringsAsFactors = FALSE
  ), chunk_size = 200L)
}

.pubtator_insert_annotations <- function(conn, query_id, annotations) {
  if (is.null(annotations) || nrow(annotations) == 0) {
    return(invisible(0L))
  }
  targets <- pubtator_unannotated_rows(conn, query_id)
  rows <- dplyr::inner_join(targets, annotations, by = "pmid", relationship = "many-to-many")
  log_info("Inserting {nrow(rows)} annotations")
  # IGNORE clips single over-long provider values instead of losing the batch.
  db_bulk_insert(
    conn, "pubtator_annotation_cache",
    as.data.frame(rows[c("search_id", PUBTATOR_ANNOTATION_COLUMNS)]),
    ignore = TRUE
  )
}
