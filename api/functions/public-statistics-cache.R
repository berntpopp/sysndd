# functions/public-statistics-cache.R
#### Cache of the public home-page statistics (category counts, gene news).
####
#### The cache key contains a fingerprint of the public entity view, the only
#### data these functions read. Whatever changes that view (an approval, a
#### rename, a deactivation, a vocabulary edit) changes the key, so the next
#### request computes the new result. Code that writes curation data does not
#### have to know about this cache.
####
#### It is separate from the analysis cache in bootstrap/init_cache.R, which the
#### API replicas and the workers share. Never call memoise::forget() on a
#### function backed by that one: it empties the whole directory, including the
#### clustering results of every other function.
####
#### Dependencies: memoise, cachem, db-helpers.R

# Every column of ndd_entity_view. NULLs are spelled out, because CONCAT_WS()
# would skip them and shift the values after them.
PUBLIC_ENTITY_VERSION_COLUMNS <- c(
  "entity_id", "hgnc_id", "symbol", "disease_ontology_id_version",
  "disease_ontology_name", "hpo_mode_of_inheritance_term",
  "hpo_mode_of_inheritance_term_name", "inheritance_filter", "ndd_phenotype",
  "ndd_phenotype_word", "entry_date", "last_update", "category", "category_id"
)


#' Fingerprint of the rows in the public entity view
#'
#' @param conn Optional connection; the global pool by default.
#' @return Character scalar that differs whenever a row was added, removed or
#'   changed.
#' @export
public_entity_data_version <- function(conn = NULL) {
  columns <- paste0("COALESCE(", PUBLIC_ENTITY_VERSION_COLUMNS, ", '\\\\N')", collapse = ", ")
  row_hash <- sprintf("CRC32(CONCAT_WS('|', %s))", columns)
  version <- db_execute_query(sprintf(
    "SELECT COUNT(*) AS n, COALESCE(SUM(%1$s), 0) AS total, COALESCE(BIT_XOR(%1$s), 0) AS mix
       FROM ndd_entity_view",
    row_hash
  ), conn = conn)
  paste(vapply(version, function(x) format(x[[1]], scientific = FALSE, digits = 20), character(1)),
    collapse = "-"
  )
}


#' Wrap the public statistics functions with their own cache
#'
#' @param data_version_fn Function returning the current data version.
#' @param version_max_age Seconds for which a data version is reused. Reading it
#'   scans the entity view (about 0.1 s), and the home page asks several times.
#'   This is also the longest time a change can take to show up.
#' @return Named list with `generate_stat_tibble_mem` and
#'   `generate_gene_news_tibble_mem`.
#' @export
memoise_public_statistics <- function(data_version_fn = public_entity_data_version,
                                      version_max_age = 2) {
  data_version <- memoise::memoise(data_version_fn, cache = cachem::cache_mem(max_age = version_max_age))
  # In memory and per process: the results are small, and entries for an old
  # data version simply age out.
  cache <- cachem::cache_mem(max_size = 20 * 1024^2, max_age = 86400, max_n = 200)
  list(
    generate_stat_tibble_mem = memoise::memoise(
      generate_stat_tibble, ~ data_version(),
      cache = cache
    ),
    generate_gene_news_tibble_mem = memoise::memoise(
      generate_gene_news_tibble, ~ data_version(),
      cache = cache
    )
  )
}
