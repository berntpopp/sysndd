# Approval, deletion and profile updates against the real schema.

library(testthat)

handler <- function(env, decorator) extract_plumber_handler(user_endpoints_path(), decorator, env)

admin_req <- function(...) {
  make_mock_req(user_id = 999999L, user_role = "Administrator", argsBody = list(...))
}

test_that("bulk approval gives new users a working password and mails it after the commit", {
  env <- local_account_stack()
  signups <- c(account_stack_user(env, "bulk1"), account_stack_user(env, "bulk2"))
  returning <- account_stack_user(env, "bulk3", password = env$hash_password("Keep-Me-123!"))
  res <- make_mock_res()

  # One id twice: the client may send a duplicate.
  body <- handler(env, "^#\\* @post bulk_approve")(
    admin_req(user_ids = c(signups, returning, signups[1])), res
  )

  expect_equal(res$status, 200L)
  expect_equal(body$processed, 3L)
  expect_length(env$sent, 3)
  expect_equal(env$approved_when_sent, c(1L, 1L, 1L))
  for (i in 1:2) {
    row <- account_stack_row(env, signups[i])
    expect_equal(row$approved, 1L)
    expect_equal(row$abbreviation, env$generate_initials("Ada", "Lovelace"))
    mail <- env$sent[[i]]
    expect_equal(mail$to, row$email)
    expect_null(mail$args$email_blind_copy)
    mailed <- Filter(function(p) grepl(p, mail$body, fixed = TRUE), env$issued_passwords)
    expect_true(env$verify_password(row$password, mailed[1]))
  }
  expect_true(env$verify_password(account_stack_row(env, returning)$password, "Keep-Me-123!"))
})

test_that("every approval route keeps a password the user already set and says so", {
  env <- local_account_stack()
  approve <- list(
    single = function(id, res) handler(env, "^#\\* @put approval")(admin_req(), res, id, "TRUE"),
    bulk = function(id, res) handler(env, "^#\\* @post bulk_approve")(admin_req(user_ids = id), res),
    dialog = function(id, res) {
      handler(env, "^#\\* @put update")(
        admin_req(user_details = list(user_id = id, approved = 1, abbreviation = "AL")), res
      )
    }
  )
  for (route in names(approve)) {
    env$sent <- list()
    id <- account_stack_user(env, paste0("own_", route), password = env$hash_password("Keep-Me-123!"))
    res <- make_mock_res()
    approve[[route]](id, res)

    expect_equal(res$status, 200L, info = route)
    row <- account_stack_row(env, id)
    expect_equal(row$approved, 1L, info = route)
    expect_true(env$verify_password(row$password, "Keep-Me-123!"), info = route)
    expect_length(env$sent, 1)
    expect_equal(env$sent[[1]]$to, row$email, info = route)
    expect_match(env$sent[[1]]$body, "password you have already set", info = route)
    expect_no_match(env$sent[[1]]$body, "[Tt]emporary", info = route)
    leaked <- vapply(env$issued_passwords, grepl, logical(1), x = env$sent[[1]]$body, fixed = TRUE)
    expect_false(any(leaked), info = route)
  }
})

test_that("rejecting never deletes a deactivated Administrator", {
  env <- local_account_stack()
  admin <- account_stack_user(env, "deactivated", role = "Administrator")
  res <- make_mock_res()
  body <- handler(env, "^#\\* @put approval")(admin_req(), res, admin, "FALSE")
  expect_equal(res$status, 403L)
  expect_match(body$error, "Administrator")
  expect_equal(nrow(account_stack_row(env, admin)), 1L)

  # The caller looked the user up before the promotion.
  stale <- data.frame(user_name = "x", email = "x@acct.example", approved = 0L, user_role = "Viewer")
  res <- make_mock_res()
  env$svc_user_approval_apply(admin_req(), res, stale, admin, FALSE)
  expect_equal(res$status, 409L)
  expect_equal(nrow(account_stack_row(env, admin)), 1L)
})

test_that("bulk approval changes nobody when one user cannot be approved", {
  env <- local_account_stack()
  pending <- account_stack_user(env, "atomic1")
  active <- account_stack_user(env, "atomic2", approved = 1L)
  res <- make_mock_res()

  handler(env, "^#\\* @post bulk_approve")(admin_req(user_ids = c(pending, active)), res)

  expect_equal(res$status, 409L)
  expect_equal(account_stack_row(env, pending)$approved, 0L)
  expect_true(is.na(account_stack_row(env, pending)$password))
  expect_length(env$sent, 0)
})

test_that("bulk approval reports users whose email failed", {
  env <- local_account_stack()
  env$mail_error <- "smtp down"
  id <- account_stack_user(env, "nomail")
  res <- make_mock_res()

  body <- handler(env, "^#\\* @post bulk_approve")(admin_req(user_ids = id), res)

  expect_equal(res$status, 200L)
  expect_equal(account_stack_row(env, id)$approved, 1L)
  expect_equal(body$email_failed, paste0(ACCOUNT_TEST_PREFIX, "nomail"))
  expect_match(body$message, "nomail")
})

test_that("approving through the edit dialog issues a password for a new signup", {
  env <- local_account_stack()
  id <- account_stack_user(env, "modal")
  res <- make_mock_res()

  body <- handler(env, "^#\\* @put update")(
    admin_req(user_details = list(user_id = id, approved = TRUE, abbreviation = "AL", user_role = "Reviewer")),
    res
  )

  row <- account_stack_row(env, id)
  expect_equal(res$status, 200L)
  expect_true(body$email_sent)
  expect_equal(row$approved, 1L)
  expect_equal(row$user_role, "Reviewer")
  expect_true(env$is_hashed(row$password))
  expect_equal(env$approved_when_sent, 1L)
})

test_that("saving an active user again keeps the password and sends no mail", {
  env <- local_account_stack()
  id <- account_stack_user(env, "modal2", approved = 1L, password = env$hash_password("Keep-Me-123!"))
  res <- make_mock_res()

  handler(env, "^#\\* @put update")(
    admin_req(user_details = list(user_id = id, approved = 1, abbreviation = "AL")), res
  )

  expect_equal(res$status, 200L)
  expect_length(env$sent, 0)
  expect_true(env$verify_password(account_stack_row(env, id)$password, "Keep-Me-123!"))
})

test_that("a failed password write leaves the account unapproved", {
  env <- local_account_stack()
  env$user_update_password <- function(...) stop("disk full")
  ids <- c(account_stack_user(env, "rb1"), account_stack_user(env, "rb2"), account_stack_user(env, "rb3"))

  handler(env, "^#\\* @put update")(
    admin_req(user_details = list(user_id = ids[1], approved = 1, abbreviation = "AL")), make_mock_res()
  )
  handler(env, "^#\\* @post bulk_approve")(admin_req(user_ids = ids[2]), make_mock_res())
  expect_error(handler(env, "^#\\* @put approval")(admin_req(), make_mock_res(), ids[3], TRUE))

  for (id in ids) expect_equal(account_stack_row(env, id)$approved, 0L)
  expect_length(env$sent, 0)
})

test_that("single approval works and a second one is refused", {
  env <- local_account_stack()
  id <- account_stack_user(env, "single")
  approve <- handler(env, "^#\\* @put approval")

  body <- approve(admin_req(), make_mock_res(), id, "TRUE")
  expect_true(body$email_sent)
  first <- account_stack_row(env, id)
  expect_equal(first$approved, 1L)
  expect_equal(first$session_epoch, 2L)

  res <- make_mock_res()
  approve(admin_req(), res, id, "TRUE")
  expect_equal(res$status, 409L)
  expect_equal(account_stack_row(env, id)$password, first$password)

  # The caller looked the user up before somebody else approved them.
  stale <- data.frame(user_name = first$user_name, email = first$email, approved = 0L)
  res <- make_mock_res()
  env$svc_user_approval_apply(admin_req(), res, stale, id, FALSE)
  expect_equal(res$status, 409L)
  expect_equal(nrow(account_stack_row(env, id)), 1L)
})

test_that("approval without a decision is refused instead of deleting the application", {
  env <- local_account_stack()
  id <- account_stack_user(env, "undecided")
  approve <- handler(env, "^#\\* @put approval")

  expect_error(approve(admin_req(), make_mock_res(), id), class = "error_400")
  expect_error(approve(admin_req(), make_mock_res(), id, "maybe"), class = "error_400")
  expect_equal(nrow(account_stack_row(env, id)), 1L)

  approve(admin_req(), make_mock_res(), id, "FALSE")
  expect_equal(nrow(account_stack_row(env, id)), 0L)
})

test_that("cleared ORCIDs do not collide and duplicates are explained", {
  env <- local_account_stack()
  a <- account_stack_user(env, "orcid1", orcid = "0000-0000-0000-0001", approved = 1L)
  b <- account_stack_user(env, "orcid2", orcid = "0000-0000-0000-0002", approved = 1L)
  profile <- handler(env, "^#\\* @put profile")
  save <- function(id, body) {
    res <- make_mock_res()
    out <- profile(make_mock_req(user_id = id, postBody = jsonlite::toJSON(body, auto_unbox = TRUE)), res)
    list(status = res$status, body = out)
  }

  expect_equal(save(a, list(orcid = ""))$status, 200L)
  expect_equal(save(b, list(orcid = ""))$status, 200L)
  expect_true(is.na(account_stack_row(env, a)$orcid))
  expect_true(is.na(account_stack_row(env, b)$orcid))

  expect_equal(save(a, list(orcid = "0000-0000-0000-0001"))$status, 200L)
  expect_equal(save(a, list(orcid = c("a", "b")))$status, 400L)
  taken <- save(b, list(orcid = "0000-0000-0000-0001"))
  expect_equal(taken$status, 400L)
  expect_match(taken$body$error, "ORCID is already in use")

  res <- make_mock_res()
  body <- handler(env, "^#\\* @put update")(
    admin_req(user_details = list(user_id = b, orcid = "0000-0000-0000-0001")), res
  )
  expect_equal(res$status, 400L)
  expect_match(body$error, "ORCID is already in use")

  # The admin form clears the field with a JSON null.
  res <- make_mock_res()
  handler(env, "^#\\* @put update")(
    admin_req(user_details = list(user_id = a, orcid = NULL, first_name = "Ada")), res
  )
  expect_equal(res$status, 200L)
  expect_true(is.na(account_stack_row(env, a)$orcid))

  expect_error(
    handler(env, "^#\\* @put update")(
      admin_req(user_details = list(user_id = b, session_epoch = 0)), make_mock_res()
    ),
    class = "error_400"
  )
})

test_that("deleting a user keeps the About pages they published", {
  env <- local_account_stack()
  author <- account_stack_user(env, "author", approved = 1L)
  admin <- account_stack_user(env, "admin", approved = 1L, role = "Administrator")
  marker <- paste0("[{\"title\":\"", ACCOUNT_TEST_PREFIX, "page\"}]")
  for (status in c("published", "draft")) {
    DBI::dbExecute(
      env$pool, "INSERT INTO about_content (user_id, sections_json, status, version) VALUES (?, ?, ?, 0)",
      params = list(author, marker, status)
    )
  }
  withr::defer(DBI::dbExecute(
    test_pool <- env$pool, "DELETE FROM about_content WHERE user_id IS NULL AND version = 0"
  ), priority = "first")
  delete <- handler(env, "^#\\* @delete delete")

  res <- make_mock_res()
  delete(admin_req(), res, admin)
  expect_equal(res$status, 403L)
  expect_equal(nrow(account_stack_row(env, admin)), 1L)

  res <- make_mock_res()
  delete(admin_req(), res, as.character(author))
  expect_equal(res$status, 200L)
  expect_equal(nrow(account_stack_row(env, author)), 0L)
  left <- DBI::dbGetQuery(env$pool, "SELECT status FROM about_content WHERE user_id IS NULL AND version = 0")
  expect_equal(left$status, "published")

  res <- make_mock_res()
  delete(admin_req(), res, author)
  expect_equal(res$status, 404L)
})

test_that("contributions need a signed-in caller", {
  env <- local_account_stack()
  env$svc_user_contributions <- function(...) "counts"
  contributions <- handler(env, "^#\\* @get <user_id>/contributions")

  expect_error(contributions(make_mock_req(), make_mock_res(), "5"), class = "error_401")
  expect_error(
    contributions(make_mock_req(user_id = 6L, user_role = "Viewer"), make_mock_res(), "5"),
    class = "error_403"
  )
  expect_no_error(contributions(make_mock_req(user_id = 5L, user_role = "Viewer"), make_mock_res(), "5"))
})
