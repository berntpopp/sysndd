# Focused request-service coverage for password-reset JSON validation (#550).

reset_request_sandbox <- function(process) {
  state <- new.env()
  state$deferred <- list()
  state$queries <- list()
  env <- make_service_sandbox(overrides = list(
    process_password_reset_request = process,
    run_after_response = function(work, label) {
      state$deferred[[length(state$deferred) + 1L]] <- work
    },
    db_execute_query = function(sql, params, ...) {
      state$queries[[length(state$queries) + 1L]] <- params
      tibble::tibble(user_id = 1, email = "a@x.com")
    },
    dw = list()
  ))
  load_service_into("functions/user-endpoint-helpers.R", env)
  load_service_into("functions/account-helpers.R", env)
  env$process_password_reset_request <- process
  load_service_into("services/user-password-profile-endpoint-service.R", env)
  list(env = env, state = state)
}

test_that("svc_user_password_reset_request answers first and looks the account up afterwards", {
  captured <- NULL
  sandbox <- reset_request_sandbox(function(email_request, user_table, dw) {
    captured <<- list(email_request = email_request, nrow_users = nrow(user_table))
    list(status = 200L, body = list(message = "ignored"))
  })

  res <- make_mock_res()
  result <- sandbox$env$svc_user_password_reset_request(list(
    postBody = '{"email":"a@x.com"}',
    HTTP_CONTENT_TYPE = "application/json"
  ), res)

  expect_equal(res$status, 200L)
  expect_match(result$message, "If an account exists")
  expect_length(sandbox$state$queries, 0)
  expect_null(captured)

  expect_length(sandbox$state$deferred, 1)
  sandbox$state$deferred[[1]]()
  expect_equal(sandbox$state$queries, list(list("a@x.com")))
  expect_equal(captured$email_request, "a@x.com")
  expect_equal(captured$nrow_users, 1)
})

test_that("svc_user_password_reset_request rejects non-JSON and malformed shapes before DB work", {
  sandbox <- reset_request_sandbox(function(...) stop("must not run"))

  request <- function(body, type = "application/json") {
    res <- make_mock_res()
    sandbox$env$svc_user_password_reset_request(
      list(postBody = body, HTTP_CONTENT_TYPE = type), res
    )
    res$status
  }

  expect_equal(request("not json"), 400L)
  expect_equal(request('{"email":["a@x.com","b@x.com"]}'), 400L)
  expect_equal(request('{"email":"not-an-address"}'), 400L)
  expect_equal(request('{"email":"a@x.com"}', "text/plain"), 415L)
  expect_length(sandbox$state$deferred, 0)
  expect_length(sandbox$state$queries, 0)
})
