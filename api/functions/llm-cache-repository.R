# functions/llm-cache-repository.R
#
# Database cache operations for LLM-generated cluster summaries.
# Provides hash generation, cache lookup, cache storage, and logging.
#
# Key features:
# - SHA256 hash generation for cache invalidation
# - Cache lookup with validation status awareness
# - Atomic cache updates (mark old as non-current, insert new)
# - Complete generation logging for all attempts (success + failure)

require(tidyverse)
require(jsonlite)
require(logger)
require(DBI)
require(digest)

log_threshold(INFO)

# Load database helper functions for repository layer access (if not already loaded)
if (!exists("db_execute_query", mode = "function")) {
  if (file.exists("functions/db-helpers.R")) {
    source("functions/db-helpers.R", local = TRUE)
  }
}

#' Generate cluster hash for cache invalidation
#'
#' Creates a SHA256 hash from sorted gene/entity identifiers.
#' When cluster composition changes, the hash changes, triggering cache invalidation.
#'
#' @param identifiers For functional clusters: tibble with hgnc_id column.
#'   For phenotype clusters: tibble with entity_id column.
#' @param cluster_type Character, either "functional" or "phenotype"
#'
#' @return Character string, 64-character SHA256 hash
#'
#' @details
#' - Functional clusters: sorts hgnc_ids, joins with comma, hashes
#' - Phenotype clusters: sorts entity_ids, joins with comma, hashes
#' - Uses digest::digest() with algo="sha256" and serialize=FALSE
#'
#' @examples
#' \dontrun{
#' # Functional cluster with gene IDs
#' ids <- tibble(hgnc_id = c(1234, 5678, 9012))
#' hash <- generate_cluster_hash(ids, "functional")
#'
#' # Phenotype cluster with entity IDs
#' ids <- tibble(entity_id = c("OMIM:123", "HP:001", "ORPHA:456"))
#' hash <- generate_cluster_hash(ids, "phenotype")
#' }
#'
#' @export
generate_cluster_hash <- function(identifiers, cluster_type = "functional") {
  if (cluster_type == "functional") {
    if (!"hgnc_id" %in% names(identifiers)) {
      log_error("Functional cluster requires hgnc_id column")
      rlang::abort(
        message = "Functional cluster identifiers must have hgnc_id column",
        class = "llm_cache_error"
      )
    }
    sorted_ids <- sort(identifiers$hgnc_id)
  } else if (cluster_type == "phenotype") {
    if (!"entity_id" %in% names(identifiers)) {
      log_error("Phenotype cluster requires entity_id column")
      rlang::abort(
        message = "Phenotype cluster identifiers must have entity_id column",
        class = "llm_cache_error"
      )
    }
    sorted_ids <- sort(identifiers$entity_id)
  } else {
    log_error("Invalid cluster_type: {cluster_type}")
    rlang::abort(
      message = paste("Invalid cluster_type:", cluster_type, "- must be 'functional' or 'phenotype'"),
      class = "llm_cache_error"
    )
  }

  id_string <- paste(sorted_ids, collapse = ",")
  hash <- digest::digest(id_string, algo = "sha256", serialize = FALSE)

  log_debug("Generated cluster hash: {substr(hash, 1, 16)}... for {length(sorted_ids)} identifiers")

  return(hash)
}


#' Get cached summary for a cluster
#'
#' Retrieves the current cached summary for a given cluster hash.
#' Returns NULL if no cached summary exists.
#'
#' @param cluster_hash Character, SHA256 hash of cluster composition
#' @param require_validated Logical, if TRUE only returns validated summaries (default: FALSE)
#'
#' @return Tibble with cached summary data, or NULL if not found.
#'   Includes: cache_id, cluster_type, cluster_number, cluster_hash,
#'   model_name, prompt_version, summary_json, tags, is_current,
#'   validation_status, created_at, validated_at, validated_by
#'
#' @details
#' - Only returns rows where is_current = TRUE
#' - If require_validated = TRUE, also requires validation_status = 'validated'
#' - summary_json is returned as-is (MySQL JSON column)
#'
#' @examples
#' \dontrun{
#' # Get any current summary (pending or validated)
#' cached <- get_cached_summary("abc123...")
#'
#' # Get only validated summaries
#' cached <- get_cached_summary("abc123...", require_validated = TRUE)
#' }
#'
#' @export
get_cached_summary <- function(cluster_hash, require_validated = FALSE,
                               prompt_version = LLM_SUMMARY_PROMPT_VERSION,
                               status = NULL) {
  log_debug("Looking up cached summary for hash: {substr(cluster_hash, 1, 16)}...")

  # Bind the prompt/code version into the lookup (#485). A summary cached by a
  # previous prompt/generation version must NOT be served after a deploy that
  # bumps LLM_SUMMARY_PROMPT_VERSION, even when the cluster's membership hash is
  # unchanged. Without this predicate an unchanged-membership cluster would keep
  # serving the pre-deploy summary forever (there is no other version dimension
  # in the cache key).
  if (require_validated) {
    result <- db_execute_query(
      "SELECT * FROM llm_cluster_summary_cache
       WHERE cluster_hash = ? AND is_current = TRUE AND validation_status = 'validated'
         AND prompt_version = ?",
      list(cluster_hash, prompt_version)
    )
  } else if (!is.null(status)) {
    # Explicit status lookup (e.g. the terminal "rejected" card): the
    # validated-only public path no longer returns non-validated rows, so a
    # rejected row must be fetched by status. (#7)
    result <- db_execute_query(
      "SELECT * FROM llm_cluster_summary_cache
       WHERE cluster_hash = ? AND is_current = TRUE AND validation_status = ?
         AND prompt_version = ?",
      list(cluster_hash, status, prompt_version)
    )
  } else {
    result <- db_execute_query(
      "SELECT * FROM llm_cluster_summary_cache
       WHERE cluster_hash = ? AND is_current = TRUE
         AND prompt_version = ?
       ORDER BY (validation_status = 'validated') DESC, cache_id DESC",
      list(cluster_hash, prompt_version)
    )
  }

  if (nrow(result) == 0) {
    log_debug("No cached summary found for hash: {substr(cluster_hash, 1, 16)}...")
    return(NULL)
  }

  log_info("Found cached summary (cache_id={result$cache_id[1]}, status={result$validation_status[1]})")
  return(result)
}


#' Save summary to cache
#'
#' Saves a new LLM-generated summary to the cache and decides, in the same
#' transaction, which row is the current one for this cluster membership.
#'
#' @param cluster_type Character, "functional" or "phenotype"
#' @param cluster_number Integer, cluster number
#' @param cluster_hash Character, SHA256 hash of cluster composition
#' @param model_name Character, name of the LLM model used (e.g., "gemini-3.5-flash")
#' @param prompt_version Character, version of the prompt template (default: "1.0")
#' @param summary_json Character or list, the structured LLM response (will be serialized to JSON)
#' @param tags Character vector or NULL, extracted tags for search/filtering
#' @param validation_status Character, "pending", "validated" or "rejected"
#'
#' @return Integer, the cache_id of the newly inserted row
#'
#' @details
#' Readers are served the validated current row of a `cluster_hash`, so:
#' - a validated summary replaces every current row of its hash;
#' - a pending or rejected one replaces only other non-validated rows. While a
#'   validated summary of the same prompt version is current, the new row is
#'   stored as history (`is_current = FALSE`) and the published one stays;
#' - rows of any other hash are never touched here. They belong to a different
#'   cluster membership and are retired by `retire_orphan_cluster_summaries()`
#'   when the snapshot that contained them is replaced.
#'
#' summary_json and tags are serialized to JSON if not already strings
#'
#' @examples
#' \dontrun{
#' cache_id <- save_summary_to_cache(
#'   cluster_type = "functional",
#'   cluster_number = 3,
#'   cluster_hash = "abc123...",
#'   model_name = "gemini-3.5-flash",
#'   prompt_version = "1.0",
#'   summary_json = list(summary = "...", key_themes = c(...)),
#'   tags = c("mitochondrial", "metabolism")
#' )
#' }
#'
#' @export
save_summary_to_cache <- function(
  cluster_type,
  cluster_number,
  cluster_hash,
  model_name,
  prompt_version = LLM_SUMMARY_PROMPT_VERSION,
  summary_json,
  tags = NULL,
  validation_status = "pending"
) {
  log_info("Saving summary to cache for cluster {cluster_type}/{cluster_number} (status={validation_status})")

  # Validate validation_status
  valid_statuses <- c("pending", "validated", "rejected")
  if (!validation_status %in% valid_statuses) {
    log_warn("Invalid validation_status '{validation_status}', defaulting to 'pending'")
    validation_status <- "pending"
  }

  # Serialize to JSON if needed - ensure plain character string for DBI binding
  summary_json_str <- if (is.character(summary_json) && length(summary_json) == 1) {
    summary_json
  } else {
    as.character(jsonlite::toJSON(summary_json, auto_unbox = TRUE, digits = NA))
  }

  # Convert NULL to NA_character_ for DBI binding (NULL has length 0, NA has length 1)
  tags_json_str <- if (is.null(tags)) {
    NA_character_
  } else if (is.character(tags) && length(tags) == 1 && startsWith(tags, "[")) {
    tags  # Already JSON
  } else {
    as.character(jsonlite::toJSON(tags, auto_unbox = FALSE))
  }

  is_validated <- identical(validation_status, "validated")

  result <- db_with_transaction(function(txn_conn) {
    # Lock the rows of this hash, so two writers agree on which one is current.
    current <- db_execute_query(
      "SELECT validation_status, prompt_version FROM llm_cluster_summary_cache
       WHERE cluster_hash = ? AND cluster_type = ? AND is_current = TRUE
       FOR UPDATE",
      list(cluster_hash, cluster_type),
      conn = txn_conn
    )
    published <- any(
      current$validation_status == "validated" & current$prompt_version == prompt_version
    )

    db_execute_statement(
      paste(
        "UPDATE llm_cluster_summary_cache SET is_current = FALSE",
        "WHERE cluster_hash = ? AND cluster_type = ? AND is_current = TRUE",
        if (!is_validated) "AND validation_status <> 'validated'"
      ),
      list(cluster_hash, cluster_type),
      conn = txn_conn
    )

    db_execute_statement(
      "INSERT INTO llm_cluster_summary_cache
       (cluster_type, cluster_number, cluster_hash, model_name, prompt_version,
        summary_json, tags, is_current, validation_status)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
      list(cluster_type, cluster_number, cluster_hash, model_name, prompt_version,
           summary_json_str, tags_json_str,
           as.integer(is_validated || !published), validation_status),
      conn = txn_conn
    )

    id_result <- db_execute_query("SELECT LAST_INSERT_ID() AS id", conn = txn_conn)
    as.integer(id_result$id[1])
  })

  log_info("Saved summary with cache_id={result}")
  return(result)
}


#' Retire orphaned current cluster-summary rows after a re-clustering (#485)
#'
#' When a snapshot is rebuilt and the cluster layout changes (e.g. phenotype
#' clustering 5 -> 3 clusters), the `is_current = TRUE` cache rows for hashes
#' that no longer exist in the published snapshot become orphans
#' (`save_summary_to_cache` only touches rows of its own hash). This helper marks
#' any current row whose `cluster_hash` is NOT in the just-published set as
#' non-current.
#'
#' IMPORTANT: retirement is by HASH membership only, never by validation_status.
#' A rejected-but-live hash that IS in the snapshot is deliberately KEPT current
#' so the terminal "could not be validated" serving state (#490) still has a row
#' to read. Do not add a status predicate here.
#'
#' @param cluster_type Character, "functional" or "phenotype".
#' @param current_hashes Character vector of cluster_hash values present in the
#'   newly-activated snapshot (from `payload$clusters$cluster_hash`).
#' @param conn Optional DB connection / pool (defaults to the resolved
#'   connection). Passing the snapshot-refresh connection keeps this on the same
#'   transactional context as the refresh.
#'
#' @return Integer count of rows retired (0 when there is nothing to retire).
#'
#' @export
retire_orphan_cluster_summaries <- function(cluster_type, current_hashes, conn = NULL) {
  # Guard: with no known current hashes we cannot safely decide what is an
  # orphan, so do nothing rather than retire everything.
  current_hashes <- as.character(current_hashes %||% character())
  current_hashes <- current_hashes[!is.na(current_hashes) & nzchar(current_hashes)]
  current_hashes <- unique(current_hashes)
  if (length(current_hashes) == 0L) {
    log_debug("retire_orphan_cluster_summaries: no current hashes, no-op")
    return(0L)
  }

  placeholders <- paste(rep("?", length(current_hashes)), collapse = ", ")
  sql <- sprintf(
    "UPDATE llm_cluster_summary_cache
        SET is_current = 0
      WHERE cluster_type = ?
        AND is_current = 1
        AND cluster_hash NOT IN (%s)",
    placeholders
  )
  affected <- db_execute_statement(
    sql,
    c(list(cluster_type), as.list(current_hashes)),
    conn = conn
  )

  if (affected > 0) {
    log_info("Retired {affected} orphan {cluster_type} cluster-summary row(s) not in the new snapshot")
  }
  as.integer(affected)
}


#' Log generation attempt
#'
#' Records an LLM generation attempt in the log table. Captures all attempts
#' including successful generations, validation failures, API errors, and timeouts.
#'
#' @param cluster_type Character, "functional" or "phenotype" (required)
#' @param cluster_number Integer, cluster number (required)
#' @param cluster_hash Character, SHA256 hash of cluster composition (required)
#' @param model_name Character, name of the LLM model used (required)
#' @param status Character, one of "success", "validation_failed", "api_error", "timeout" (required)
#' @param prompt_text Character, the prompt sent to the LLM (required)
#' @param response_json Character, list, or NULL, the raw LLM response
#' @param validation_errors Character or NULL, validation failure details
#' @param tokens_input Integer or NULL, input token count
#' @param tokens_output Integer or NULL, output token count
#' @param latency_ms Integer or NULL, API call latency in milliseconds
#' @param error_message Character or NULL, error message for failed attempts
#'
#' @return Integer, the log_id of the inserted row
#'
#' @details
#' - All generation attempts should be logged for debugging and prompt improvement
#' - response_json is serialized to JSON if not already a string
#' - Optional parameters (tokens, latency, errors) can be NULL
#'
#' @examples
#' \dontrun{
#' # Log successful generation
#' log_id <- log_generation_attempt(
#'   cluster_type = "functional",
#'   cluster_number = 3,
#'   cluster_hash = "abc123...",
#'   model_name = "gemini-3.5-flash",
#'   status = "success",
#'   prompt_text = "Analyze this cluster...",
#'   response_json = result$summary,
#'   tokens_input = 1500,
#'   tokens_output = 300,
#'   latency_ms = 2500
#' )
#'
#' # Log failed attempt
#' log_id <- log_generation_attempt(
#'   cluster_type = "functional",
#'   cluster_number = 3,
#'   cluster_hash = "abc123...",
#'   model_name = "gemini-3.5-flash",
#'   status = "api_error",
#'   prompt_text = "Analyze this cluster...",
#'   error_message = "429 Too Many Requests"
#' )
#' }
#'
#' @export
log_generation_attempt <- function(
  cluster_type,
  cluster_number,
  cluster_hash,
  model_name,
  status,
  prompt_text,
  response_json = NULL,
  validation_errors = NULL,
  tokens_input = NULL,
  tokens_output = NULL,
  latency_ms = NULL,
  error_message = NULL
) {
  log_debug("Logging generation attempt: status={status}, cluster={cluster_type}/{cluster_number}")

  # Serialize response_json if needed - ensure plain character string for DBI binding
  # Convert NULL to NA_character_ for DBI binding (NULL has length 0, NA has length 1)
  response_json_str <- if (is.null(response_json)) {
    NA_character_
  } else if (is.character(response_json) && length(response_json) == 1) {
    response_json
  } else {
    as.character(jsonlite::toJSON(response_json, auto_unbox = TRUE, digits = NA))
  }

  # Convert NULL to NA for DBI binding (NULL has length 0, NA has length 1)
  # DBI::dbBind requires all parameters to have length 1
  validation_errors_val <- if (is.null(validation_errors)) NA_character_ else validation_errors
  tokens_input_val <- if (is.null(tokens_input)) NA_integer_ else as.integer(tokens_input)
  tokens_output_val <- if (is.null(tokens_output)) NA_integer_ else as.integer(tokens_output)
  latency_ms_val <- if (is.null(latency_ms)) NA_integer_ else as.integer(latency_ms)
  error_message_val <- if (is.null(error_message)) NA_character_ else error_message

  # One transaction, so LAST_INSERT_ID() is read on the inserting connection.
  log_id <- db_with_transaction(function(txn_conn) {
    db_execute_statement(
      "INSERT INTO llm_generation_log
       (cluster_type, cluster_number, cluster_hash, model_name, prompt_text,
        response_json, validation_errors, tokens_input, tokens_output,
        latency_ms, status, error_message)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
      list(
        cluster_type, cluster_number, cluster_hash, model_name, prompt_text,
        response_json_str, validation_errors_val, tokens_input_val, tokens_output_val,
        latency_ms_val, status, error_message_val
      ),
      conn = txn_conn
    )
    as.integer(db_execute_query("SELECT LAST_INSERT_ID() AS id", conn = txn_conn)$id[1])
  })

  if (status != "success") {
    log_warn("Generation attempt logged with status={status}, log_id={log_id}")
  } else {
    log_debug("Generation attempt logged: log_id={log_id}")
  }

  return(log_id)
}


#' Update validation status of a cached summary
#'
#' Allows admins to manually update validation status.
#' Useful for correcting judge verdicts or manually validating summaries.
#'
#' @param cache_id Integer, the cache_id to update
#' @param validation_status Character, new status ("pending", "validated", "rejected")
#' @param validated_by Integer or NULL, user_id of the admin who decided
#'
#' @return Character: "updated", "not_found" when `cache_id` does not exist,
#'   "superseded" when the row was replaced by a newer one, or "invalid_status".
#'   Database errors propagate to the caller.
#'
#' @details
#' Two kinds of rows can be decided on: the current row of a cluster, and a
#' `pending` or `rejected` row that is newer than it (a forced regeneration the
#' judge did not accept, kept next to the published summary). A rejection can
#' therefore be taken back until a newer summary is published. Validating either makes it the
#' only current row of its cluster, in one transaction.
#'
#' @examples
#' \dontrun{
#' # Manually validate a pending summary
#' update_validation_status(cache_id = 123, validation_status = "validated", validated_by = 1L)
#'
#' # Mark a summary as rejected
#' update_validation_status(cache_id = 456, validation_status = "rejected")
#' }
#'
#' @export
update_validation_status <- function(cache_id, validation_status, validated_by = NULL) {
  valid_statuses <- c("pending", "validated", "rejected")
  if (!validation_status %in% valid_statuses) {
    log_error("Invalid validation_status: {validation_status}")
    return("invalid_status")
  }
  cache_id <- suppressWarnings(as.integer(cache_id))
  user_id <- if (is.null(validated_by)) NA_integer_ else as.integer(validated_by)

  outcome <- db_with_transaction(function(txn_conn) {
    # Lock every row of the cluster, like save_summary_to_cache().
    rows <- db_execute_query(
      "SELECT r.cache_id, r.cluster_hash, r.cluster_type, r.is_current, r.validation_status
       FROM llm_cluster_summary_cache r
       JOIN llm_cluster_summary_cache t
         ON t.cluster_hash = r.cluster_hash AND t.cluster_type = r.cluster_type
       WHERE t.cache_id = ?
       FOR UPDATE",
      list(cache_id),
      conn = txn_conn
    )
    row <- rows[rows$cache_id == cache_id, ]
    if (nrow(row) == 0L) {
      return("not_found")
    }
    current_ids <- rows$cache_id[rows$is_current == 1]
    is_candidate <- row$validation_status %in% c("pending", "rejected") &&
      any(current_ids < cache_id)
    if (row$is_current != 1 && !is_candidate) {
      return("superseded")
    }

    if (validation_status == "validated") {
      db_execute_statement(
        "UPDATE llm_cluster_summary_cache SET is_current = (cache_id = ?)
         WHERE cluster_hash = ? AND cluster_type = ? AND (is_current = TRUE OR cache_id = ?)",
        list(cache_id, row$cluster_hash, row$cluster_type, cache_id),
        conn = txn_conn
      )
    }
    db_execute_statement(
      "UPDATE llm_cluster_summary_cache
       SET validation_status = ?,
           validated_at = CASE WHEN ? = 'validated' THEN NOW() ELSE NULL END,
           validated_by = ?
       WHERE cache_id = ?",
      list(validation_status, validation_status, user_id, cache_id),
      conn = txn_conn
    )
    "updated"
  })

  log_info("Validation status {validation_status} for cache_id={cache_id}: {outcome}")
  outcome
}
