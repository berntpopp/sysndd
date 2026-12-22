# tests/testthat/helper-skip.R
# Utility for skipping slow tests

#' Skip test unless RUN_SLOW_TESTS environment variable is set
#'
#' Use this for tests that take >5 seconds (DB operations, external APIs)
skip_if_not_slow_tests <- function() {
  testthat::skip_if_not(
    Sys.getenv("RUN_SLOW_TESTS") == "true",
    "Slow test - set RUN_SLOW_TESTS=true to run"
  )
}

skip_if_sysndd_api_not_running <- function(base_url = "http://localhost:8000") {
  is_running <- tryCatch(
    {
      resp <- httr2::request(paste0(base_url, "/api/version")) %>%
        httr2::req_timeout(2) %>%
        httr2::req_perform()
      body <- httr2::resp_body_json(resp)

      identical(httr2::resp_status(resp), 200L) &&
        is.list(body) &&
        "title" %in% names(body) &&
        identical(body$title[[1]], "SysNDD API")
    },
    error = function(e) FALSE
  )

  if (!is_running) {
    testthat::skip(sprintf("SysNDD API not running on %s", base_url))
  }
}

#' Skip when a running service is missing, or fail when the run promised one
#'
#' A job that starts the API and Mailpit sets `REQUIRE_TEST_API=true`. Without
#' it, a wrong port or a broken probe would turn the whole suite into skips that
#' look like success.
skip_or_fail_without_service <- function(reason) {
  if (identical(Sys.getenv("REQUIRE_TEST_API"), "true")) {
    stop(reason, " (REQUIRE_TEST_API=true)", call. = FALSE)
  }
  testthat::skip(reason)
}

#' Skip (or fail, see above) unless an API answers its health check
#'
#' @param api_root URL up to and including the API path prefix.
#' @param host_header Optional `Host` header, for an API behind a proxy.
skip_if_test_api_unavailable <- function(api_root, host_header = Sys.getenv("API_HOST_HEADER", "")) {
  # The router is mounted at /health/ and Plumber does not match the path
  # without the trailing slash.
  problem <- tryCatch({
    request <- httr2::request(paste0(api_root, "/health/"))
    if (nzchar(host_header)) {
      request <- httr2::req_headers(request, Host = host_header)
    }
    request <- httr2::req_error(httr2::req_timeout(request, 5), is_error = function(resp) FALSE)
    status <- httr2::resp_status(httr2::req_perform(request))
    if (status != 200L) paste("health check answered", status)
  }, error = conditionMessage)

  if (!is.null(problem)) {
    skip_or_fail_without_service(sprintf("API not available at %s: %s", api_root, problem))
  }
}
