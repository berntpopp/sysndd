# Which failures of the auth routes are a 401, and signup conflicts.

library(testthat)

auth_handler <- function(env, decorator) {
  extract_plumber_handler(
    file.path(get_api_dir(), "endpoints", "authentication_endpoints.R"), decorator, env
  )
}

signin <- function(env, user, password) {
  res <- make_mock_res()
  body <- auth_handler(env, "^#\\* @post authenticate")(
    list(
      HTTP_CONTENT_TYPE = "application/json",
      postBody = jsonlite::toJSON(list(user_name = user, password = password), auto_unbox = TRUE)
    ), res
  )
  list(status = res$status, body = body)
}

refresh <- function(env, token) {
  res <- make_mock_res()
  body <- auth_handler(env, "^#\\* @get refresh")(list(HTTP_AUTHORIZATION = token), res)
  list(status = res$status, body = body)
}

test_that("rejected credentials are a 401, a broken database is not", {
  env <- local_account_stack()
  id <- account_stack_user(env, "signin", approved = 1L, password = env$hash_password("Right-1!"))
  name <- paste0(ACCOUNT_TEST_PREFIX, "signin")

  expect_equal(signin(env, name, "Wrong-1!")$status, 401L)
  expect_equal(signin(env, name, "Right-1!")$status, 200L)

  token <- env$auth_generate_token(account_stack_row(env, id), env$dw)$refresh_token
  expect_equal(refresh(env, paste("Bearer", token))$status, 200L)
  expect_equal(refresh(env, "Bearer nonsense")$status, 401L)

  env$pool <- structure(list(), class = "unreachable")
  expect_error(signin(env, name, "Right-1!"))
  expect_error(refresh(env, paste("Bearer", token)))
})

test_that("an account whose approval was never decided cannot sign in", {
  env <- local_account_stack()
  hash <- env$hash_password("Right-1!")
  account_stack_user(env, "undecided", approved = NA, password = hash)
  account_stack_user(env, "pending", approved = 0L, password = hash)

  for (name in c("undecided", "pending")) {
    outcome <- signin(env, paste0(ACCOUNT_TEST_PREFIX, name), "Right-1!")
    expect_equal(outcome$status, 401L, info = name)
  }
})

test_that("a request without a Content-Type is a 415", {
  env <- local_account_stack()
  res <- make_mock_res()
  auth_handler(env, "^#\\* @post authenticate")(list(postBody = "{}"), res)
  expect_equal(res$status, 415L)
})

test_that("a second signup with a taken name or address gets a 400", {
  env <- local_account_stack()
  env$user_status_allowed <- c("Administrator", "Curator", "Reviewer", "Viewer")
  signup <- function(suffix, ...) {
    details <- utils::modifyList(list(
      user_name = paste0(ACCOUNT_TEST_PREFIX, "sign", suffix),
      email = paste0("sign", suffix, "@acct.example"),
      orcid = sprintf("0000-0000-0000-%04d", suffix),
      first_name = "Ada", family_name = "Lovelace",
      comment = "I would like to help with curation.", terms_agreed = "accepted"
    ), list(...))
    res <- make_mock_res()
    out <- auth_handler(env, "^#\\* @post signup")(
      list(
        HTTP_CONTENT_TYPE = "application/json",
        postBody = jsonlite::toJSON(details, auto_unbox = TRUE)
      ), res
    )
    list(status = res$status, body = if (identical(out, res)) res$body else out)
  }

  expect_equal(signup(9001)$status, 200L)
  expect_length(env$sent, 1)
  expect_true(env$sent[[1]]$args$background)

  taken <- signup(9002, email = "sign9001@acct.example")
  expect_equal(taken$status, 400L)
  expect_match(taken$body, "already in use")
  expect_length(env$sent, 1)
})
