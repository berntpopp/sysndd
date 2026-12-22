# Password reset against the real schema: token contents, single use, separation
# from session tokens, and a mail server that does not answer.

library(testthat)

json_req <- function(body, ...) {
  c(list(
    postBody = jsonlite::toJSON(body, auto_unbox = TRUE),
    HTTP_CONTENT_TYPE = "application/json"
  ), list(...))
}

request_reset <- function(env, email) {
  handler <- extract_plumber_handler(user_endpoints_path(), "^#\\* @post password/reset/request", env)
  res <- make_mock_res()
  body <- handler(json_req(list(email = email)), res)
  later::run_now(1)
  list(status = res$status, body = body)
}

change_password <- function(env, token, password = "Brand-New-1!") {
  handler <- extract_plumber_handler(user_endpoints_path(), "^#\\* @post password/reset/change", env)
  res <- make_mock_res()
  req <- json_req(list(password = password, password_confirm = password))
  if (!is.null(token)) req$HTTP_AUTHORIZATION <- paste("Bearer", token)
  body <- handler(req, res)
  list(status = res$status, body = body)
}

mailed_token <- function(env) {
  body <- env$sent[[length(env$sent)]]$body
  sub(".*/PasswordReset/([A-Za-z0-9._-]+).*", "\\1", gsub("\n", " ", body))
}

authenticate <- function(env, token) {
  env$require_auth(
    list(
      REQUEST_METHOD = "PUT", PATH_INFO = "/api/user/profile",
      HTTP_AUTHORIZATION = paste("Bearer", token)
    ) |> list2env(envir = new.env()),
    make_mock_res()
  )
}

test_that("a mailed link changes the password exactly once", {
  env <- local_account_stack()
  id <- account_stack_user(env, "reset", approved = 1L, password = env$hash_password("Old-Pass-1!"))

  # Another spelling of the stored address.
  expect_equal(request_reset(env, "RESET@acct.example")$status, 200L)
  expect_length(env$sent, 1)
  token <- mailed_token(env)

  expect_equal(change_password(env, token)$status, 201L)
  expect_true(env$verify_password(account_stack_row(env, id)$password, "Brand-New-1!"))
  expect_equal(change_password(env, token, "Another-One-2!")$status, 409L)
})

test_that("a user who never had a password can set one", {
  env <- local_account_stack()
  id <- account_stack_user(env, "firstpass", approved = 1L)
  request_reset(env, "firstpass@acct.example")

  expect_equal(change_password(env, mailed_token(env))$status, 201L)
  expect_true(env$verify_password(account_stack_row(env, id)$password, "Brand-New-1!"))
})

test_that("known and unknown addresses get the same answer", {
  env <- local_account_stack()
  account_stack_user(env, "known", approved = 1L, password = "x")
  env$mail_error <- "smtp down"

  expect_identical(
    request_reset(env, "known@acct.example"),
    request_reset(env, "nobody@acct.example")
  )
  expect_length(env$sent, 1)
})

test_that("an address without an account keeps the process busy just as long", {
  env <- local_account_stack()
  account_stack_user(env, "timed", approved = 1L, password = "x")
  source_api_file("functions/account-helpers.R", local = FALSE, envir = env)
  suppressPackageStartupMessages(library(blastula))
  withr::local_envvar(SMTP_PASSWORD = "unused")
  # Nothing listens on port 1; only the work in this process is measured.
  env$dw[c("mail_noreply_host", "mail_noreply_port", "mail_noreply_user")] <- list("127.0.0.1", 1L, "")
  env$dw$mail_noreply_use_ssl <- FALSE

  deferred <- NULL
  env$run_after_response <- function(work, label) deferred <<- work
  busy_time <- function(address) {
    # Not through the route: it allows only a few requests per minute.
    env$svc_user_password_reset_request(json_req(list(email = address)), make_mock_res())
    elapsed <- system.time(deferred())[["elapsed"]]
    env$.mail_background$pending <- 0L
    elapsed
  }
  for (address in c("timed@acct.example", "nobody@acct.example")) busy_time(address)
  times <- replicate(15, c(
    known = busy_time("timed@acct.example"), unknown = busy_time("nobody@acct.example")
  ))

  # Without the same work the unknown address takes about a tenth of the time.
  expect_gt(median(times["unknown", ]) / median(times["known", ]), 0.5)
})

test_that("reset tokens and session tokens are not interchangeable", {
  env <- local_account_stack()
  id <- account_stack_user(env, "tokens", approved = 1L, password = env$hash_password("Old-Pass-1!"))
  request_reset(env, "tokens@acct.example")
  reset_token <- mailed_token(env)
  user <- account_stack_row(env, id)
  session_token <- env$auth_generate_token(user, env$dw)$access_token

  expect_error(authenticate(env, reset_token), class = "error_401")
  expect_null(env$auth_validate_token(reset_token, env$dw))
  expect_no_error(authenticate(env, session_token))
  expect_equal(change_password(env, session_token)$status, 401L)
  expect_true(env$verify_password(account_stack_row(env, id)$password, "Old-Pass-1!"))
})

test_that("missing, broken and expired reset tokens are a 401", {
  env <- local_account_stack()
  env$dw$refresh <- -60
  account_stack_user(env, "expired", approved = 1L, password = "x")
  request_reset(env, "expired@acct.example")

  expect_equal(change_password(env, mailed_token(env))$status, 401L)
  expect_equal(change_password(env, "not.a.token")$status, 401L)
  expect_equal(change_password(env, NULL)$status, 401L)
})

test_that("the token does not carry a fast hash of the stored password", {
  env <- local_account_stack()
  stored <- "legacy-plaintext"
  account_stack_user(env, "claims", approved = 1L, password = stored)
  request_reset(env, "claims@acct.example")

  claims <- jose::jwt_decode_hmac(mailed_token(env), secret = charToRaw(env$dw$secret))
  expect_match(claims$hash, "^[0-9a-f]{64}$")
  expect_equal(claims$hash, env$password_reset_fingerprint(stored, env$dw))
  other_salt <- utils::modifyList(env$dw, list(salt = "another"))
  expect_false(claims$hash == env$password_reset_fingerprint(stored, other_salt))
})

test_that("a silent mail server delays neither the reset request nor other requests", {
  env <- local_account_stack()
  account_stack_user(env, "stall", approved = 1L, password = "x")

  # Accepts connections in the kernel backlog and never answers them.
  mail_port <- httpuv::randomPort()
  silent <- callr::r_bg(function(port) {
    listener <- serverSocket(port)
    Sys.sleep(120)
  }, list(port = mail_port))
  withr::defer(silent$kill())

  api_port <- httpuv::randomPort()
  api <- callr::r_bg(function(test_dir, port, mail_port, prefix) {
    setwd(test_dir)
    library(testthat)
    for (helper in c("helper-paths.R", "helper-db.R", "helper-user-endpoint-services.R",
                     "helper-account-stack.R")) source(helper, local = FALSE)
    # A second prefix, so that the set-up of this process deletes nothing.
    ACCOUNT_TEST_PREFIX <<- prefix
    env <- local_account_stack(frame = globalenv())
    source_api_file("functions/account-helpers.R", local = FALSE, envir = env)
    suppressPackageStartupMessages(library(blastula))
    Sys.setenv(SMTP_PASSWORD = "unused")
    env$dw[c("mail_noreply_host", "mail_noreply_port", "mail_noreply_user")] <-
      list("127.0.0.1", mail_port, "")
    env$dw$mail_noreply_use_ssl <- FALSE
    user_routes <- plumber::pr(user_endpoints_path(), envir = env)
    plumber::pr_set_error(user_routes, env$errorHandler)
    router <- plumber::pr()
    router <- plumber::pr_get(router, "/ping", function() "pong")
    router <- plumber::pr_mount(router, "/api/user", user_routes)
    plumber::pr_run(router, host = "127.0.0.1", port = port, quiet = TRUE, docs = FALSE)
  }, list(
    test_dir = file.path(get_api_dir(), "tests", "testthat"),
    port = api_port, mail_port = mail_port, prefix = "zz_acct_child_"
  ), stderr = "2>&1", stdout = "|")
  withr::defer(api$kill())
  base_url <- sprintf("http://127.0.0.1:%d", api_port)
  wait_for(function() {
    if (!api$is_alive()) stop("API process ended: ", paste(api$read_all_output_lines(), collapse = "\n"))
    !is.null(tryCatch(curl::curl_fetch_memory(paste0(base_url, "/ping")), error = function(e) NULL))
  }, timeout = 60)

  post <- function(email) {
    handle <- curl::new_handle(postfields = sprintf("{\"email\":\"%s\"}", email))
    curl::handle_setheaders(handle, "Content-Type" = "application/json")
    curl::curl_fetch_memory(paste0(base_url, "/api/user/password/reset/request"), handle)
  }

  request_time <- system.time(response <- post("stall@acct.example"))[["elapsed"]]
  expect_equal(response$status_code, 200L)
  ping_times <- vapply(1:10, function(i) {
    Sys.sleep(0.2)
    system.time(curl::curl_fetch_memory(paste0(base_url, "/ping")))[["elapsed"]]
  }, numeric(1))

  # The mail really is under way: the reset date is stamped before sending.
  expect_false(is.na(DBI::dbGetQuery(
    env$pool, "SELECT password_reset_date FROM user WHERE email = 'stall@acct.example'"
  )[[1]]))
  expect_lt(request_time, 3)
  expect_lt(max(ping_times), 3)
})
