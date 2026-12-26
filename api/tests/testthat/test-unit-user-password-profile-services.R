# Focused profile and password-reset-change service coverage.

test_that("svc_user_profile_update requires authentication", {
  env <- make_service_sandbox()
  load_service_into("services/user-password-profile-endpoint-service.R", env)
  res <- make_mock_res()
  env$svc_user_profile_update(list(postBody = "{}"), res)
  expect_equal(res$status, 401L)
})

test_that("svc_user_profile_update validates unique email and ORCID fields", {
  invalid_email <- make_service_sandbox(overrides = list(is_valid_email = function(x) FALSE))
  load_service_into("services/user-password-profile-endpoint-service.R", invalid_email)
  res <- make_mock_res()
  result <- invalid_email$svc_user_profile_update(
    list(user_id = 1, postBody = '{"email":"not-an-email"}'), res
  )
  expect_equal(res$status, 400L)
  expect_match(result$error, "Invalid email")

  duplicate <- make_service_sandbox(overrides = list(
    is_valid_email = function(x) TRUE,
    db_execute_query = function(...) tibble::tibble(user_id = 2L)
  ))
  load_service_into("services/user-password-profile-endpoint-service.R", duplicate)
  res <- make_mock_res()
  result <- duplicate$svc_user_profile_update(
    list(user_id = 1, postBody = '{"email":"taken@example.com"}'), res
  )
  expect_equal(res$status, 400L)
  expect_match(result$error, "already in use")

  invalid_orcid <- make_service_sandbox()
  load_service_into("services/user-password-profile-endpoint-service.R", invalid_orcid)
  res <- make_mock_res()
  result <- invalid_orcid$svc_user_profile_update(
    list(user_id = 1, postBody = '{"orcid":"not-an-orcid"}'), res
  )
  expect_equal(res$status, 400L)
  expect_match(result$error, "Invalid ORCID")
})

test_that("svc_user_profile_update persists normalized fields and rejects empty updates", {
  updated <- NULL
  env <- make_service_sandbox(overrides = list(
    user_update = function(user_id, updates) updated <<- list(user_id = user_id, updates = updates)
  ))
  load_service_into("services/user-password-profile-endpoint-service.R", env)
  res <- make_mock_res()
  result <- env$svc_user_profile_update(
    list(user_id = 1, postBody = '{"orcid":"0000-0001-2345-678x"}'), res
  )
  expect_equal(res$status, 200L)
  expect_equal(updated$updates$orcid, "0000-0001-2345-678X")
  expect_true("orcid" %in% result$updated_fields)

  empty_res <- make_mock_res()
  env$svc_user_profile_update(list(user_id = 1, postBody = "{}"), empty_res)
  expect_equal(empty_res$status, 400L)
})

# The whole flow, on the real schema, is in test-integration-password-reset.R.
reset_change <- function(claims = list(), user = list(), sent = list()) {
  now <- as.integer(Sys.time())
  dw <- list(secret = "sekrit", salt = "salty")
  env <- make_service_sandbox(overrides = list(
    dw = dw,
    hash_password = function(pw) paste0("hashed:", pw),
    user_update_password = function(user_id, hash) sent$hash <<- hash,
    db_execute_query = function(sql, params) {
      if (identical(user, "none")) return(tibble::tibble())
      tibble::as_tibble(utils::modifyList(list(
        user_id = 1L, user_name = "alice", email = "a@x.com", password = "currentpw",
        password_reset_date = as.POSIXct(now, origin = "1970-01-01", tz = "UTC")
      ), user))
    },
    db_execute_statement = function(sql, params) {
      sent$cleared <<- params
      1L
    }
  ))
  load_service_into("core/security.R", env)
  env$hash_password <- function(pw) paste0("hashed:", pw)
  load_service_into("functions/user-endpoint-helpers.R", env)
  load_service_into("services/user-password-profile-endpoint-service.R", env)

  claims <- utils::modifyList(list(
    user_id = 1, user_name = "alice", email = "a@x.com",
    hash = env$password_reset_fingerprint("currentpw", dw),
    purpose = "password_reset", iat = now, exp = now + 900
  ), claims)
  token <- jose::jwt_encode_hmac(
    do.call(jose::jwt_claim, claims), secret = charToRaw(dw$secret)
  )
  res <- make_mock_res()
  result <- env$svc_user_password_reset_change(list(
    postBody = '{"password":"NewPass1!","password_confirm":"NewPass1!"}',
    HTTP_AUTHORIZATION = paste("Bearer", token)
  ), res)
  list(status = res$status, body = result, sent = sent)
}

test_that("svc_user_password_reset_change rejects expired or missing users", {
  expired <- reset_change(claims = list(exp = as.integer(Sys.time()) - 60))
  expect_equal(expired$status, 401L)
  expect_match(expired$body$error, "expired")

  expect_equal(reset_change(user = "none")$status, 404L)
})

test_that("svc_user_password_reset_change rejects claims that no longer match the user", {
  for (outcome in list(
    reset_change(claims = list(hash = "WRONG-HASH")),
    reset_change(user = list(password = "changed since")),
    reset_change(user = list(email = "new@x.com")),
    reset_change(user = list(password_reset_date = as.POSIXct(NA)))
  )) {
    expect_equal(outcome$status, 409L)
    expect_match(outcome$body$error, "Password or JWT input problem")
    expect_null(outcome$sent$hash)
  }
})

test_that("svc_user_password_reset_change succeeds for valid claims and password", {
  outcome <- reset_change()
  expect_equal(outcome$status, 201L)
  expect_equal(outcome$body$message, "Password successfully changed.")
  expect_equal(outcome$sent$hash, "hashed:NewPass1!")
  expect_equal(outcome$sent$cleared[[1]], 1)
})
