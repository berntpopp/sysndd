## -------------------------------------------------------------------##
# api/core/filters.R
#
# Part of the Phase D.D6 extract-bootstrap refactor.
#
# Hosts the named Plumber filter functions that used to live inline
# in start_sysndd_api.R, plus the 404 and error handlers. `corsFilter`
# is attached to the root router in api/bootstrap/mount_endpoints.R via
# pr_filter(); authentication is `require_auth` from core/middleware.R.
## -------------------------------------------------------------------##

#* @filter cors
corsFilter <- function(req, res) {
  # CORS configuration for credentialed requests (sticky session cookies)
  #
  # IMPORTANT: When using withCredentials:true on the frontend, browsers require:
  # 1. Access-Control-Allow-Origin to be the SPECIFIC origin (not "*")
  # 2. Access-Control-Allow-Credentials: true
  # 3. Vary: Origin header for proper caching
  #
  # Without this, sticky session cookies are silently dropped by the browser,
  # causing job status polling to hit random containers and return 404 errors.
  #
  # Firefox is stricter about CORS than Chrome/Edge - missing or incorrect

  # CORS headers on preflight can cause 502 errors in Firefox specifically.
  # See: https://github.com/berntpopp/sysndd/issues/143

  # Get the request origin
  origin <- req$HTTP_ORIGIN


  # Build allowed origins list from environment variable + development defaults
  # CORS_ALLOWED_ORIGINS: comma-separated list of allowed origins
  # e.g., "https://example.com,https://staging.example.com"
  env_origins <- Sys.getenv("CORS_ALLOWED_ORIGINS", "")

  # Parse environment variable into vector (handle empty string case)
  custom_origins <- if (nzchar(env_origins)) {
    trimws(strsplit(env_origins, ",")[[1]])
  } else {
    character(0)
  }

  # Development defaults (only included outside production)
  dev_origins <- c(
    "http://localhost",
    "http://localhost:80",
    "http://localhost:5173", # Vite dev server
    "http://127.0.0.1",
    "http://127.0.0.1:80",
    "http://127.0.0.1:5173"
  )

  env_mode <- tolower(Sys.getenv("ENVIRONMENT", "local"))
  is_production <- identical(env_mode, "production")
  is_development <- identical(env_mode, "development")

  # In production, never auto-allow localhost/127.0.0.1 with credentials.
  allowed_origins <- if (is_production) {
    unique(custom_origins)
  } else {
    unique(c(custom_origins, dev_origins))
  }

  # Log configured origins at startup (only once per session via memoization pattern)
  if (!exists(".cors_origins_logged", envir = .GlobalEnv)) {
    if (length(custom_origins) > 0) {
      message(sprintf("[%s] CORS: Configured allowed origins: %s", Sys.time(), paste(custom_origins, collapse = ", ")))
    } else if (is_production) {
      message(sprintf("[%s] CORS: Production mode with no CORS_ALLOWED_ORIGINS configured", Sys.time()))
    } else {
      message(sprintf(
        "[%s] CORS: No custom origins configured, using development defaults only",
        Sys.time()
      ))
    }
    assign(".cors_origins_logged", TRUE, envir = .GlobalEnv)
  }

  # Determine if origin is allowed
  origin_allowed <- !is.null(origin) && origin %in% allowed_origins

  # Set CORS headers based on origin validation
  if (origin_allowed) {
    # Origin is in allowlist - allow with credentials
    res$setHeader("Access-Control-Allow-Origin", origin)
    res$setHeader("Access-Control-Allow-Credentials", "true")
    res$setHeader("Vary", "Origin") # Critical for proper caching
  } else if (is.null(origin)) {
    # No origin header (same-origin request or non-browser client like curl)
    # Use first allowed origin as default (omit in prod when no origins configured)
    default_origin <- if (length(custom_origins) > 0) {
      custom_origins[1]
    } else if (!is_production) {
      "http://localhost"
    } else {
      NULL
    }
    if (!is.null(default_origin)) {
      res$setHeader("Access-Control-Allow-Origin", default_origin)
      res$setHeader("Access-Control-Allow-Credentials", "true")
      res$setHeader("Vary", "Origin")
    }
  } else if (is_development) {
    # Development mode: allow any origin but log for debugging
    log_debug("CORS: Development mode allowing unlisted origin", origin = origin)
    res$setHeader("Access-Control-Allow-Origin", origin)
    res$setHeader("Access-Control-Allow-Credentials", "true")
    res$setHeader("Vary", "Origin")
  } else {
    # Production mode: reject unknown origins
    # Return proper CORS error instead of allowing (security best practice)
    log_warn("CORS: Blocked request from unknown origin in production",
             origin = origin,
             allowed = paste(allowed_origins, collapse = ", "))
    res$status <- 403
    res$serializer <- plumber::serializer_unboxed_json(type = "application/problem+json")
    return(list(
      type = "https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/403",
      title = "Forbidden",
      status = 403,
      detail = "Origin not allowed by CORS policy"
    ))
  }

  # Browsers hide other response headers from a cross-origin frontend.
  res$setHeader("Access-Control-Expose-Headers", "X-About-Version")

  # Handle preflight OPTIONS requests
  if (req$REQUEST_METHOD == "OPTIONS") {
    res$setHeader("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, PATCH, OPTIONS")
    res$setHeader(
      "Access-Control-Allow-Headers",
      req$HTTP_ACCESS_CONTROL_REQUEST_HEADERS %||% "Content-Type, Authorization"
    )
    # Cache preflight response for 24 hours (reduces preflight requests)
    res$setHeader("Access-Control-Max-Age", "86400")
    # 204 No Content is more appropriate for preflight than 200
    res$status <- 204
    return(list())
  }

  plumber::forward()
}

# Longest path a route accepts, in bytes. Handlers decode path parameters with
# utils::URLdecode(), which takes time in proportion to the square of the length.
# A search term of 500 characters fits, percent-encoded.
PATH_MAX_LENGTH <- 8192L

#* @filter path_length
pathLengthFilter <- function(req, res) {
  if (nchar(req$PATH_INFO, type = "bytes") > PATH_MAX_LENGTH) {
    stop_for_bad_request(sprintf("The path is too long (at most %d bytes)", PATH_MAX_LENGTH))
  }
  plumber::forward()
}

#' Route-level 404 Not Found Handler (RFC 9457 compliant)
#'
#' Handles requests to non-existent routes/endpoints.
#' This is separate from resource-level 404s handled by error_404.
#'
#' @param req Plumber request object
#' @param res Plumber response object
#' @return RFC 9457 problem details response
notFoundHandler <- function(req, res) {
  res$status <- 404
  # Let the serializer set Content-Type so problem+json is emitted exactly once
  # (a manual setHeader plus the serializer's own type yields a duplicate header).
  res$serializer <- plumber::serializer_unboxed_json(type = "application/problem+json")
  list(
    type = "https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/404",
    title = "Not Found",
    status = 404,
    detail = sprintf("The requested endpoint '%s' does not exist", request_full_path(req)),
    instance = request_full_path(req)
  )
}

#' Error handler middleware for RFC 9457 compliance.
#'
#' Wraps every unhandled exception in a problem+json response.
#' Classed errors from core/errors.R (error_400, error_401, ...)
#' map to the corresponding HTTP status; everything else becomes
#' a 500 with a redacted detail message.
#'
#' @param req Plumber request object
#' @param res Plumber response object
#' @param err Condition raised by the endpoint
#' @return RFC 9457 problem details response
errorHandler <- function(req, res, err) {
  # Get error message safely
  err_msg <- tryCatch(
    conditionMessage(err),
    error = function(e) "An error occurred"
  )

  tryCatch({
    req_method <- if (!is.null(req$REQUEST_METHOD)) req$REQUEST_METHOD else "UNKNOWN"
    req_path <- request_full_path(req) %||% "unknown"
    err_class <- class(err)[1]
    log_msg <- db_loggable_message(err_msg)
    log_error(
      "API error [{req_method} {req_path}]: {err_class} - {log_msg}",
      error_class = err_class,
      error_message = log_msg,
      endpoint = request_full_path(req),
      request = sanitize_request(req)
    )
  }, error = function(e) {
    # Fallback logging if structured logging fails
    cat(sprintf("[ERROR] %s: %s\n", class(err)[1], err_msg), file = stderr())
  })

  # Get request path for 'instance' field (RFC 9457)
  instance <- tryCatch(request_full_path(req), error = function(e) NULL)

  # Helper to create RFC 9457 problem response
  # Uses unbox() wrapper for proper scalar serialization
  make_problem_response <- function(title, status_code, detail_msg) {
    res$status <- status_code
    # serializer_unboxed_json sets Content-Type to problem+json exactly once;
    # a manual setHeader plus the serializer's own type yields a duplicate header.
    res$serializer <- plumber::serializer_unboxed_json(type = "application/problem+json")
    list(
      type = paste0("https://developer.mozilla.org/en-US/docs/Web/HTTP/Status/", status_code),
      title = title,
      status = status_code,
      detail = detail_msg,
      instance = instance
    )
  }

  # Handle custom classed errors from core/errors.R
  # Create RFC 9457 problem details directly based on error class
  if (inherits(err, "error_400")) {
    return(make_problem_response("Bad Request", 400, err_msg))
  }

  if (inherits(err, "error_401")) {
    return(make_problem_response("Unauthorized", 401, err_msg))
  }

  if (inherits(err, "error_403")) {
    return(make_problem_response("Forbidden", 403, err_msg))
  }

  if (inherits(err, "error_404")) {
    return(make_problem_response("Not Found", 404, err_msg))
  }

  if (inherits(err, "error_409")) {
    return(make_problem_response("Conflict", 409, err_msg))
  }

  # Plumber parses a JSON body before any handler runs, so invalid JSON arrives
  # here as a bare parse error: that is the client's fault, not ours.
  body_raw <- tryCatch(req$bodyRaw, error = function(e) NULL)
  content_type <- tryCatch(req$HTTP_CONTENT_TYPE, error = function(e) NULL)
  # Without a content type plumber parses a body starting with { or [ as JSON.
  is_json <- if (length(content_type) == 0 || !nzchar(content_type)) {
    isTRUE(body_raw[1] %in% charToRaw("{["))
  } else {
    isTRUE(grepl("json", content_type, ignore.case = TRUE))
  }
  if (length(body_raw) > 0 && is_json &&
    !isTRUE(tryCatch(jsonlite::validate(rawToChar(body_raw)), error = function(e) FALSE))) {
    return(make_problem_response("Bad Request", 400, "Malformed JSON request body"))
  }

  # The query string is decoded before any handler runs as well, and a null byte
  # cannot be part of a text.
  query <- tryCatch(req$QUERY_STRING, error = function(e) NULL)
  if (isTRUE(grepl("%00", query, fixed = TRUE))) {
    return(make_problem_response("Bad Request", 400, "Malformed query string: null byte"))
  }

  # Unhandled exception = 500 Internal Server Error
  # Don't expose internal details to client
  return(make_problem_response("Internal Server Error", 500, "An unexpected error occurred"))
}
