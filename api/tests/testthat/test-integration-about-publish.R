# About page drafts and versions against the real schema.

library(testthat)

about_call <- function(env, decorator, user_id = NULL, ...) {
  handler <- extract_plumber_handler(
    file.path(get_api_dir(), "endpoints", "about_endpoints.R"), decorator, env
  )
  res <- make_mock_res()
  res$headers <- list()
  res$setHeader <- function(name, value) res$headers[[name]] <- value
  args <- list(...)
  body <- if ("req" %in% names(formals(handler))) {
    handler(make_mock_req(user_id = user_id, user_role = "Administrator", argsBody = args), res)
  } else {
    handler(res)
  }
  list(status = res$status, body = body, version = as.integer(res$headers[["X-About-Version"]]))
}

page <- function(title) list(list(section_id = "s", title = title))

# Published rows outlive their author, so remove them by version number.
local_about <- function(frame = parent.frame()) {
  env <- local_account_stack(frame)
  before <- env$svc_about_published_version()
  pool <- env$pool
  withr::defer(
    DBI::dbExecute(pool, "DELETE FROM about_content WHERE version > ?", params = list(before)),
    envir = frame, priority = "first"
  )
  env$before <- before
  env$anna <- account_stack_user(env, "anna", role = "Administrator", approved = 1L)
  env$ben <- account_stack_user(env, "ben", role = "Administrator", approved = 1L)
  env
}

test_that("publishing over somebody else's newer version is refused", {
  env <- local_about()
  opened <- about_call(env, "^#\\* @get /draft", env$anna)
  expect_equal(opened$version, env$before)

  about_call(env, "^#\\* @put /draft", env$anna, sections = page("anna draft"), base_version = opened$version)
  by_ben <- about_call(env, "^#\\* @post /publish", env$ben, sections = page("ben"), base_version = env$before)
  expect_equal(by_ben$status, 200L)
  expect_equal(by_ben$body$version, env$before + 1L)

  # Anna returns later: her draft still belongs to the version she started from.
  returned <- about_call(env, "^#\\* @get /draft", env$anna)
  expect_equal(returned$body$title, "anna draft")
  expect_equal(returned$version, env$before)
  # Saving again without a base does not move it.
  about_call(env, "^#\\* @put /draft", env$anna, sections = page("anna draft 2"))
  expect_equal(about_call(env, "^#\\* @get /draft", env$anna)$version, env$before)

  refused <- about_call(
    env, "^#\\* @post /publish", env$anna,
    sections = page("anna"), base_version = returned$version
  )
  expect_equal(refused$status, 409L)
  expect_equal(refused$body$current_version, env$before + 1L)
  expect_null(refused$body$version)

  live <- about_call(env, "^#\\* @get /published")
  expect_equal(live$body$title, "ben")
  expect_equal(live$version, env$before + 1L)
  # The refused draft is kept.
  expect_equal(about_call(env, "^#\\* @get /draft", env$anna)$body$title, "anna draft 2")
})

test_that("publishing without base_version still works", {
  env <- local_about()
  first <- about_call(env, "^#\\* @post /publish", env$anna, sections = page("one"))
  second <- about_call(env, "^#\\* @post /publish", env$ben, sections = page("two"))
  expect_equal(c(first$body$version, second$body$version), env$before + 1:2)
})

test_that("an invalid base_version is a 400", {
  env <- local_about()
  expect_error(
    about_call(env, "^#\\* @post /publish", env$anna, sections = page("x"), base_version = "abc"),
    class = "error_400"
  )
})

test_that("a failed publish is reported as a failure", {
  env <- local_about()
  failed <- about_call(env, "^#\\* @post /publish", 2000000000L, sections = page("no such author"))
  expect_equal(failed$status, 500L)
  expect_match(failed$body$error, "Failed to publish")
  expect_null(failed$body$message)
})
