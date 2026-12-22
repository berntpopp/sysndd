# Account mail against a small SMTP server on the loopback interface.
#
# The server runs in a second R process. In "hang" mode it accepts connections
# and never speaks, which is what an overloaded relay looks like to the API.

library(testthat)

fake_smtp <- function(mode, frame = parent.frame()) {
  out <- withr::local_tempfile(.local_envir = frame)
  port <- httpuv::randomPort()
  server <- callr::r_bg(function(port, mode, out) {
    listener <- serverSocket(port)
    file.create(out)
    repeat {
      con <- socketAccept(listener, blocking = TRUE, open = "r+b", timeout = 60)
      if (mode == "hang") {
        Sys.sleep(60)
        next
      }
      say <- function(line) {
        writeBin(charToRaw(paste0(line, "\r\n")), con)
        flush(con)
      }
      say("220 fake")
      in_data <- FALSE
      repeat {
        line <- readLines(con, n = 1L)
        if (length(line) == 0L) break
        cat(line, "\n", sep = "", file = out, append = TRUE)
        if (in_data) {
          if (line == ".") {
            in_data <- FALSE
            say("250 stored")
          }
        } else if (line == "DATA") {
          in_data <- TRUE
          say("354 go on")
        } else if (line == "QUIT") {
          say("221 bye")
          break
        } else if (mode == "refuse" && startsWith(line, "RCPT")) {
          say("550 no such user")
        } else {
          say("250 ok")
        }
      }
      close(con)
    }
  }, list(port = port, mode = mode, out = out))
  withr::defer(server$kill(), envir = frame)
  wait_for(function() file.exists(out), timeout = 20)
  list(port = port, received = function() readLines(out, warn = FALSE))
}

mail_env <- function(port, frame = parent.frame()) {
  withr::local_envvar(SMTP_PASSWORD = "unused", .local_envir = frame)
  env <- new.env(parent = globalenv())
  env$`%||%` <- rlang::`%||%`
  env$dw <- list(
    mail_noreply_user = "", mail_noreply_host = "127.0.0.1",
    mail_noreply_port = port, mail_noreply_use_ssl = FALSE
  )
  suppressPackageStartupMessages(library(blastula))
  source_api_file("functions/mail-transport.R", local = FALSE, envir = env)
  source_api_file("functions/account-helpers.R", local = FALSE, envir = env)
  env
}

send_test_mail <- function(env, ...) {
  env$send_noreply_email(
    email_body = "<p>Hello \u00c4da</p>", email_subject = "Welcome",
    email_recipient = "ada@example.org", html_content = TRUE, ...
  )
}

run_loop_until <- function(done, timeout = 15) {
  deadline <- Sys.time() + timeout
  while (!done() && Sys.time() < deadline) later::run_now(0.1)
}

test_that("a waiting send gives up on a silent mail server", {
  smtp <- fake_smtp("hang")
  env <- mail_env(smtp$port)
  env$MAIL_TOTAL_TIMEOUT_SECONDS <- 2L

  elapsed <- system.time(expect_error(send_test_mail(env)))[["elapsed"]]

  expect_lt(elapsed, 8)
})

test_that("the default limits are short enough for an interactive request", {
  env <- mail_env(1L)
  expect_lte(env$MAIL_CONNECT_TIMEOUT_SECONDS, 5)
  expect_lte(env$MAIL_TOTAL_TIMEOUT_SECONDS, 10)
  # Nobody waits for a background send, but a busy process must not end it.
  expect_gte(env$MAIL_BACKGROUND_CONNECT_TIMEOUT_SECONDS, 15)
})

test_that("a background send returns at once and is delivered by the event loop", {
  smtp <- fake_smtp("accept")
  env <- mail_env(smtp$port)
  failures <- character(0)

  elapsed <- system.time(
    send_test_mail(
      env, background = TRUE, email_blind_copy = "curator@example.org",
      on_failure = function(reason) failures <<- c(failures, reason)
    )
  )[["elapsed"]]
  expect_lt(elapsed, 2)
  expect_equal(env$.mail_background$pending, 1L)

  run_loop_until(function() env$.mail_background$pending == 0L)

  expect_equal(failures, character(0))
  received <- smtp$received()
  expect_true(any(grepl("^MAIL FROM:<noreply@sysndd.org>", received)))
  expect_true(any(grepl("^RCPT TO:<ada@example.org>", received)))
  expect_true(any(grepl("^RCPT TO:<curator@example.org>", received)))
  expect_true(any(grepl("^Subject: Welcome", received)))
  # The blind copy must not be visible to the recipient.
  expect_false(any(grepl("^(Bcc|To):.*curator", received, ignore.case = TRUE)))
})

test_that("background and waiting sends produce the same envelope and headers", {
  # One server each: it serves a single connection, and curl keeps that open.
  smtp <- fake_smtp("accept")
  send_test_mail(mail_env(smtp$port))
  waiting <- smtp$received()

  smtp <- fake_smtp("accept")
  env <- mail_env(smtp$port)
  send_test_mail(env, background = TRUE)
  run_loop_until(function() env$.mail_background$pending == 0L)
  background <- smtp$received()

  stable <- function(lines) {
    grep("^(MAIL|RCPT|Subject|From|To|MIME-Version|Content-Type: (text|multipart))", lines, value = TRUE) |>
      sub(pattern = "boundary=.*", replacement = "")
  }
  expect_gt(length(stable(waiting)), 4)
  expect_equal(stable(background), stable(waiting))
})

test_that("a refused background send reaches on_failure and the queue empties", {
  smtp <- fake_smtp("refuse")
  env <- mail_env(smtp$port)
  failures <- character(0)

  send_test_mail(env, background = TRUE, on_failure = function(reason) failures <<- c(failures, reason))
  run_loop_until(function() env$.mail_background$pending == 0L)

  expect_length(failures, 1)
  expect_equal(env$.mail_background$pending, 0L)
})

test_that("the event loop serves other work while a background send hangs", {
  smtp <- fake_smtp("hang")
  env <- mail_env(smtp$port)
  ticks <- numeric(0)
  tick <- function() {
    ticks[[length(ticks) + 1L]] <<- as.numeric(Sys.time())
    if (length(ticks) < 60L) later::later(tick, 0.05)
  }

  send_test_mail(env, background = TRUE)
  tick()
  run_loop_until(function() length(ticks) >= 60L)

  # Requests come in on the same loop: a tick that is late is a late answer.
  expect_length(ticks, 60)
  expect_lt(max(diff(ticks)), 1.5)
  expect_equal(env$.mail_background$pending, 1L)
})

test_that("a mail that timed out while the process was busy is sent once more", {
  smtp <- fake_smtp("accept")
  env <- mail_env(smtp$port)
  env$MAIL_BACKGROUND_TOTAL_TIMEOUT_SECONDS <- 1L
  failures <- character(0)

  send_test_mail(env, background = TRUE, on_failure = function(reason) failures <<- c(failures, reason))
  # The conversation has started, then a long request holds the process.
  run_loop_until(function() any(grepl("^EHLO", smtp$received())))
  Sys.sleep(1.5)
  env$MAIL_BACKGROUND_TOTAL_TIMEOUT_SECONDS <- 10L
  run_loop_until(function() env$.mail_background$pending == 0L)

  expect_equal(failures, character(0))
  expect_length(grep("^Subject: Welcome", smtp$received()), 1)
})

test_that("a mail is tried twice at most", {
  smtp <- fake_smtp("hang")
  env <- mail_env(smtp$port)
  env$MAIL_BACKGROUND_TOTAL_TIMEOUT_SECONDS <- 1L
  failures <- character(0)

  send_test_mail(env, background = TRUE, on_failure = function(reason) failures <<- c(failures, reason))
  elapsed <- system.time(run_loop_until(function() env$.mail_background$pending == 0L))[["elapsed"]]

  expect_match(failures, "timed? ?out", ignore.case = TRUE)
  expect_gt(elapsed, 1.8)
  expect_equal(env$.mail_background$pending, 0L)
})

test_that("a dry run composes the mail but contacts nobody", {
  smtp <- fake_smtp("accept")
  env <- mail_env(smtp$port)
  composed <- 0L
  compose <- env$.mail_smtp_handle
  env$.mail_smtp_handle <- function(...) {
    composed <<- composed + 1L
    compose(...)
  }

  send_test_mail(env, background = TRUE, dry_run = TRUE)
  run_loop_until(function() FALSE, timeout = 1)

  expect_equal(composed, 1L)
  expect_equal(env$.mail_background$pending, 0L)
  expect_length(smtp$received(), 0)
  expect_error(send_test_mail(env, dry_run = TRUE), "needs background")
})

test_that("the background queue is bounded", {
  env <- mail_env(1L)
  env$.mail_background$pending <- env$MAIL_BACKGROUND_MAX_PENDING
  expect_error(send_test_mail(env, background = TRUE), "queue is full")
})

test_that("an error in deferred work does not escape into the event loop", {
  env <- mail_env(1L)
  ran <- FALSE
  env$run_after_response(function() {
    ran <<- TRUE
    stop("lookup failed")
  }, label = "test")
  expect_false(ran)
  expect_no_error(run_loop_until(function() ran, timeout = 5))
  expect_true(ran)
})
