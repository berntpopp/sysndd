# functions/llm-client.R
#
# HTTP / SDK calls to LLM providers (Gemini via ellmer).
# Contains the core API interaction layer: model selection, chat calls,
# retry logic with exponential backoff, and configuration checks.
#
# Split from llm-service.R as part of v11.0 Phase D (D1).

require(glue)
require(logger)
require(jsonlite)

# Make ellmer optional - LLM features require it but basic API functions don't
if (!requireNamespace("ellmer", quietly = TRUE)) {
  log_warn("ellmer package not available - LLM client disabled")
}

# Time and retry limits of one Gemini request (EXTERNAL_PROXY_GEMINI_* overrides).
llm_gemini_budget <- function() {
  external_proxy_budget("gemini", default_timeout = 120, default_max = 300, default_tries = 3L)
}

#' HTTP status behind a provider error
#'
#' @param error Condition raised by the SDK, possibly wrapping the HTTP error.
#' @return Integer status, or NA for a network failure, timeout or parse error.
#' @keywords internal
llm_error_http_status <- function(error) {
  while (inherits(error, "condition")) {
    http_class <- grep("^httr2_http_[0-9]{3}$", class(error), value = TRUE)
    if (length(http_class) > 0L) {
      return(as.integer(sub("httr2_http_", "", http_class[[1]], fixed = TRUE)))
    }
    error <- error$parent
  }
  NA_integer_
}

# A 4xx answer will be the same next time (bad key, unknown model, bad request);
# only "too many requests" and "request timeout" are worth another try.
.llm_error_is_permanent <- function(status) {
  !is.na(status) && status >= 400L && status < 500L && !status %in% c(408L, 429L)
}

# Gemini answers an invalid or expired key with 400, not 401.
.llm_error_is_key_refused <- function(error) {
  text <- character()
  while (inherits(error, "condition")) {
    body <- if (inherits(error$resp, "httr2_response")) {
      tryCatch(httr2::resp_body_string(error$resp), error = function(e) NULL)
    }
    text <- c(text, conditionMessage(error), body)
    error <- error$parent
  }
  any(grepl("API_KEY_INVALID|API key (not valid|expired)", text, ignore.case = TRUE))
}

# One chat call. The SDK would retry by itself with a five minute timeout per
# try; llm_chat_structured() is the only place that retries.
.llm_chat_once <- function(prompt, type, model, timeout_seconds) {
  old_options <- options(ellmer_max_tries = 1, ellmer_timeout_s = timeout_seconds)
  on.exit(options(old_options), add = TRUE)

  chat <- ellmer::chat_google_gemini(model = model)
  # chat_structured expects the prompt as an unnamed argument (part of ...)
  value <- chat$chat_structured(prompt, type = type)
  tokens <- tryCatch(chat$get_tokens(), error = function(e) NULL)
  total <- function(column) {
    if (is.null(tokens[[column]])) NULL else as.integer(sum(tokens[[column]], na.rm = TRUE))
  }
  list(value = value, tokens_input = total("input"), tokens_output = total("output"))
}

#' Ask Gemini for a structured answer
#'
#' The single retry layer for summary generation and judging: honours the rate
#' limit, bounds each call and the whole sequence, backs off exponentially, and
#' gives up at once on errors that cannot go away.
#'
#' @param prompt Character prompt.
#' @param type ellmer type specification of the answer.
#' @param model Character Gemini model name.
#' @param max_attempts Integer, calls before giving up.
#' @param on_failure Function(message, status, latency_ms) called per failed call.
#' @param sleep_fn Sleep function (injectable for tests).
#'
#' @return List with `value`, `tokens_input`, `tokens_output`, `latency_ms`,
#'   `attempts`. Raises an `llm_provider_error` with `attempts` and `permanent`
#'   (TRUE when other clusters would fail in the same way) otherwise.
#' @export
llm_chat_structured <- function(prompt, type, model,
                                max_attempts = llm_gemini_budget()$max_tries,
                                on_failure = NULL,
                                sleep_fn = Sys.sleep) {
  budget <- llm_gemini_budget()
  sequence_start <- Sys.time()
  attempt <- 0L

  repeat {
    attempt <- attempt + 1L
    llm_rate_limit_wait()
    call_start <- Sys.time()
    answer <- tryCatch(
      .llm_chat_once(prompt, type, model, budget$timeout_seconds),
      error = function(e) e
    )
    latency_ms <- as.integer(as.numeric(difftime(Sys.time(), call_start, units = "secs")) * 1000)
    if (!inherits(answer, "error")) {
      return(c(answer, list(latency_ms = latency_ms, attempts = attempt)))
    }

    status <- llm_error_http_status(answer)
    error_message <- conditionMessage(answer)
    log_warn("Gemini call {attempt}/{max_attempts} failed: {error_message}")
    if (is.function(on_failure)) {
      on_failure(error_message, status, latency_ms)
    }

    elapsed <- as.numeric(difftime(Sys.time(), sequence_start, units = "secs"))
    if (.llm_error_is_permanent(status) || attempt >= max_attempts || elapsed >= budget$max_seconds) {
      rlang::abort(
        error_message,
        class = "llm_provider_error",
        attempts = attempt,
        http_status = status,
        # The key, the project or the model is refused, whatever the prompt.
        permanent = status %in% c(401L, 403L, 404L) ||
          (status %in% 400L && .llm_error_is_key_refused(answer))
      )
    }
    sleep_fn(GEMINI_RATE_LIMIT$backoff_base^attempt + runif(1, 0, 1))
  }
}

# The generation log is a record, not a step of the pipeline: a database error
# while logging must neither repeat a paid call nor lose its result.
llm_log_attempt_safe <- function(...) {
  tryCatch(
    log_generation_attempt(...),
    error = function(e) {
      log_warn("Failed to write the LLM generation log: {conditionMessage(e)}")
      invisible(NULL)
    }
  )
}

#' Generate cluster summary using Gemini API
#'
#' Calls the Gemini API via llm_chat_structured() to generate a structured
#' summary, and logs every attempt.
#'
#' @param cluster_data List containing identifiers and term_enrichment
#' @param cluster_type Character, "functional" or "phenotype"
#' @param model Character, Gemini model name (defaults to get_default_gemini_model())
#' @param max_retries Integer, maximum number of calls (default: the Gemini budget)
#' @param top_n_terms Integer, number of enrichment terms per category (default: 20)
#'
#' @return List with:
#'   - success: Logical, TRUE if generation succeeded
#'   - summary: List with structured summary (if success)
#'   - tokens_input: Integer, input token count
#'   - tokens_output: Integer, output token count
#'   - latency_ms: Integer, API call latency
#'   - error: Character, error message (if failed)
#'   - error_code: Character, "llm_model_invalid" or "provider_error" (if failed)
#'   - permanent: Logical, TRUE when the key or model is refused (if failed)
#'   - attempts: Integer, number of attempts made
#'
#' @examples
#' \dontrun{
#' result <- generate_cluster_summary(
#'   cluster_data = list(
#'     identifiers = tibble(hgnc_id = 1:10, symbol = paste0("GENE", 1:10)),
#'     term_enrichment = tibble(category = "GO", term = "pathway", fdr = 0.001)
#'   ),
#'   cluster_type = "functional",
#'   model = "gemini-3.5-flash"
#' )
#' }
#'
#' @export
generate_cluster_summary <- function(
  cluster_data,
  cluster_type = "functional",
  model = NULL,
  max_retries = llm_gemini_budget()$max_tries,
  top_n_terms = 20,
  cluster_hash = NULL
) {
  # Use default model if not specified
  if (is.null(model)) {
    model <- get_default_gemini_model()
  }

  model_validation <- llm_model_config_validate(model)
  if (!isTRUE(model_validation$valid)) {
    error_message <- model_validation$message
    if (
      !is.character(error_message) ||
        length(error_message) != 1L ||
        is.na(error_message) ||
        !nzchar(error_message)
    ) {
      error_message <- paste("Invalid Gemini model:", model)
    }
    logger::log_error("Invalid Gemini model configuration: {error_message}")
    return(list(
      success = FALSE,
      error = error_message,
      error_code = "llm_model_invalid",
      permanent = TRUE,
      model_name = model,
      attempts = 0L,
      model_config = model_validation
    ))
  }

  # Debug logging for daemon execution
  logger::log_debug("generate_cluster_summary called for {cluster_type} cluster")

  # Check for API key (presence only — never log length or value).
  api_key <- Sys.getenv("GEMINI_API_KEY")
  logger::log_debug("GEMINI_API_KEY present: {nzchar(api_key)}")

  if (!is_gemini_configured()) {
    logger::log_error("GEMINI_API_KEY not set")
    rlang::abort(
      "GEMINI_API_KEY environment variable is not set. Please set it to your Gemini API key.",
      class = "llm_service_error"
    )
  }

  # Validate cluster_type
  if (!cluster_type %in% c("functional", "phenotype")) {
    rlang::abort(
      paste("Invalid cluster_type:", cluster_type, "- must be 'functional' or 'phenotype'"),
      class = "llm_service_error"
    )
  }

  # Validate identifiers are non-empty
  if (!"identifiers" %in% names(cluster_data) || nrow(cluster_data$identifiers) == 0) {
    rlang::abort(
      "cluster_data must contain non-empty identifiers",
      class = "llm_service_error"
    )
  }

  # Cluster hash for logging. Prefer the authoritative hash threaded from the
  # caller (batch generator -> generate_and_validate_with_judge) so the
  # llm_generation_log.cluster_hash matches llm_cluster_summary_cache.cluster_hash
  # (#490 secondary). Only recompute from identifiers when no hash was passed.
  cluster_hash <- if (!is.null(cluster_hash) && nzchar(cluster_hash)) {
    cluster_hash
  } else if ("identifiers" %in% names(cluster_data)) {
    id_col <- if (cluster_type == "functional") "hgnc_id" else "entity_id"
    if (id_col %in% names(cluster_data$identifiers)) {
      generate_cluster_hash(cluster_data$identifiers, cluster_type)
    } else {
      digest::digest(as.character(cluster_data), algo = "sha256", serialize = FALSE)
    }
  } else {
    digest::digest(as.character(cluster_data), algo = "sha256", serialize = FALSE)
  }

  # Get cluster number if available
  cluster_number <- cluster_data$cluster_number %||% 0L

  # Select type specification based on cluster type
  type_spec <- if (cluster_type == "functional") {
    functional_cluster_summary_type
  } else {
    phenotype_cluster_summary_type
  }

  # Build prompt using the appropriate builder for cluster type
  # For phenotype clusters: include all significant phenotypes (|v.test| > 2)
  # For functional clusters: use top N terms per category
  prompt <- if (cluster_type == "phenotype") {
    build_phenotype_cluster_prompt(cluster_data, vtest_threshold = 2)
  } else {
    build_cluster_prompt(cluster_data, top_n_terms = top_n_terms)
  }

  log_info("Generating {cluster_type} cluster summary with model={model}")

  log_attempt <- function(...) {
    llm_log_attempt_safe(
      cluster_type = cluster_type,
      cluster_number = as.integer(cluster_number),
      cluster_hash = cluster_hash,
      model_name = model,
      prompt_text = prompt,
      ...
    )
  }

  answer <- tryCatch(
    llm_chat_structured(
      prompt, type_spec, model,
      max_attempts = max_retries,
      on_failure = function(error_message, http_status, latency_ms) {
        timed_out <- grepl("timeout|timed.?out", tolower(error_message))
        log_attempt(
          status = if (timed_out) "timeout" else "api_error",
          latency_ms = latency_ms,
          error_message = error_message
        )
      }
    ),
    llm_provider_error = function(e) e
  )

  if (inherits(answer, "llm_provider_error")) {
    log_error("LLM generation failed after {answer$attempts} attempt(s): {conditionMessage(answer)}")
    return(list(
      success = FALSE,
      error = conditionMessage(answer),
      error_code = "provider_error",
      permanent = isTRUE(answer$permanent),
      attempts = answer$attempts
    ))
  }

  log_attempt(
    status = "success",
    response_json = answer$value,
    tokens_input = answer$tokens_input,
    tokens_output = answer$tokens_output,
    latency_ms = answer$latency_ms
  )
  log_info("Generated {cluster_type} cluster summary in {answer$latency_ms}ms")

  list(
    success = TRUE,
    summary = answer$value,
    tokens_input = answer$tokens_input,
    tokens_output = answer$tokens_output,
    latency_ms = answer$latency_ms,
    attempts = answer$attempts
  )
}


#' Check if Gemini API is configured
#'
#' Utility function to verify API key is set before attempting operations.
#'
#' @return Logical, TRUE if GEMINI_API_KEY is set
#'
#' @export
is_gemini_configured <- function() {
  api_key <- trimws(Sys.getenv("GEMINI_API_KEY"))
  placeholder_keys <- c(
    "your_gemini_api_key_here",
    "your-api-key",
    "your_api_key_here",
    "YOUR_GEMINI_API_KEY",
    "YOUR_API_KEY"
  )

  nzchar(api_key) && !is.na(api_key) && !api_key %in% placeholder_keys
}
