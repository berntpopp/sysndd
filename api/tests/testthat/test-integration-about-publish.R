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

# Runs in a second R process: save the page as `author` at the same moment as the
# other writer. The pause before the INSERT is where both would hold the gap lock.
about_writer <- function(test_dir, dir, name, action, author) {
  outcome <- tryCatch(
    {
      setwd(test_dir)
      library(testthat)
      for (helper in c("helper-paths.R", "helper-db.R", "helper-user-endpoint-services.R",
                       "helper-account-stack.R")) source(helper, local = FALSE)
      # A second prefix, so that the set-up of this process deletes nothing.
      ACCOUNT_TEST_PREFIX <<- "zz_acct_child_"
      env <- local_account_stack(frame = globalenv())
      write_now <- env$db_execute_statement
      env$db_execute_statement <- function(sql, ...) {
        if (startsWith(sql, "INSERT INTO about_content")) Sys.sleep(1)
        write_now(sql, ...)
      }
      file.create(file.path(dir, paste0(name, ".ready")))
      while (length(list.files(dir, "ready$")) < 2) Sys.sleep(0.01)
      res <- new.env()
      res$status <- 200L
      req <- list(user_id = author, argsBody = list(sections = list(list(title = name))))
      list(body = env[[action]](req, res), status = res$status)
    },
    error = function(e) list(status = 0L, body = conditionMessage(e))
  )
  # Report through a file and stay until killed: processx may take the parent
  # process down when a background R process ends by itself.
  part <- file.path(dir, paste0(name, ".part"))
  saveRDS(outcome, part)
  file.rename(part, file.path(dir, paste0(name, ".rds")))
  Sys.sleep(300)
}

run_about_writers <- function(env, action) {
  dir <- withr::local_tempdir()
  authors <- c("anna", "ben")
  writers <- lapply(authors, function(name) {
    callr::r_bg(about_writer, list(
      test_dir = file.path(get_api_dir(), "tests", "testthat"), dir = dir,
      name = name, action = action, author = env[[name]]
    ))
  })
  withr::defer(for (writer in writers) writer$kill())
  files <- file.path(dir, paste0(authors, ".rds"))
  wait_for(function() all(file.exists(files)), timeout = 60)
  lapply(files, readRDS)
}

test_that("simultaneous publishes are handled one after the other", {
  env <- local_about()
  published <- run_about_writers(env, "svc_about_publish")

  expect_equal(lapply(published, `[[`, "status"), list(200L, 200L))
  versions <- vapply(published, function(result) as.integer(result$body$version %||% NA), 0L)
  expect_setequal(versions, env$before + 1:2)
})

test_that("two people can save their first draft at the same time", {
  env <- local_about()
  # Neither has a draft, so the DELETE before the INSERT finds no row to lock.
  saved <- run_about_writers(env, "svc_about_save_draft")
  expect_equal(lapply(saved, `[[`, "status"), list(200L, 200L))
})
