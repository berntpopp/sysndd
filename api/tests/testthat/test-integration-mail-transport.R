# Account mail against a small SMTP server on the loopback interface.
#
# The server runs in a second R process. In "hang" mode it accepts connections
# and never speaks, which is what an overloaded relay looks like to the API.

library(testthat)

fake_smtp <- function(mode, frame = parent.frame()) {
  out <- withr::local_tempfile(.local_envir = frame)
  last_err <- ""
  for (attempt in seq_len(5L)) {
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
    }, list(port = port, mode = mode, out = out), user_profile = FALSE)
    wait_for(function() file.exists(out) || !server$is_alive(), timeout = 20)
    if (file.exists(out) && server$is_alive()) {
      withr::defer(server$kill(), envir = frame)
      return(list(port = port, received = function() readLines(out, warn = FALSE)))
    }
    last_err <- tryCatch(server$read_all_error(), error = function(e) conditionMessage(e))
    tryCatch(server$kill(), error = function(e) NULL)
    if (file.exists(out)) unlink(out)
  }
  stop(sprintf("fake_smtp failed to bind after 5 attempts: %s", last_err), call. = FALSE)
}

# Runs `code` in an R process of its own, so that a crash becomes an error.
# It polls: processx's own wait() crashes with some R builds.
run_apart <- function(code, args) {
  child <- callr::r_bg(code, args)
  withr::defer(child$kill())
  wait_for(function() !child$is_alive(), timeout = 60)
  child$get_result()
}

mail_credentials <- function(port) {
  structure(
    list(host = "127.0.0.1", port = port, use_ssl = FALSE, user = "", password = "unused"),
    class = c("creds", "blastula_creds")
  )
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

test_that("both sends produce the envelope and headers of blastula::smtp_send()", {
  stable <- function(lines) {
    grep("^(MAIL|RCPT|Subject|From|To|MIME-Version|Content-Type: (text|multipart))", lines, value = TRUE) |>
      sub(pattern = "boundary=.*", replacement = "")
  }
  # One server each: it serves a single connection.
  smtp <- fake_smtp("accept")
  # In a process of its own, because smtp_send() can crash the one it runs in.
  run_apart(function(credentials) {
    blastula::smtp_send(
      blastula::compose_email(body = blastula::md("Hello")),
      from = "noreply@sysndd.org", to = "ada@example.org", subject = "Welcome",
      credentials = credentials
    )
  }, list(credentials = mail_credentials(smtp$port)))
  reference <- stable(smtp$received())
  expect_gt(length(reference), 4)

  smtp <- fake_smtp("accept")
  send_test_mail(mail_env(smtp$port))
  expect_equal(stable(smtp$received()), reference)

  smtp <- fake_smtp("accept")
  env <- mail_env(smtp$port)
  send_test_mail(env, background = TRUE)
  run_loop_until(function() env$.mail_background$pending == 0L)
  expect_equal(stable(smtp$received()), reference)
})

test_that("a waiting send reports a refused recipient", {
  smtp <- fake_smtp("refuse")
  expect_error(send_test_mail(mail_env(smtp$port)), "mail was not sent")
})

test_that("no API code sends mail through curl's shared connections", {
  dirs <- file.path(get_api_dir(), c("functions", "services", "endpoints", "core"))
  code <- unlist(lapply(list.files(dirs, "[.]R$", full.names = TRUE, recursive = TRUE), function(path) {
    sub("#.*", "", readLines(path, warn = FALSE))
  }))
  expect_equal(grep("smtp_send\\(|send_mail\\(", code, value = TRUE), character(0))
})

test_that("mail can be sent after a web server closed an idle HTTP/2 connection", {
  node <- Sys.which("node")
  skip_if(!nzchar(node), "node is not installed (serves HTTP/2)")
  dir <- withr::local_tempdir()
  script <- file.path(dir, "server.js")
  writeLines(c(
    "const server = require('http2').createServer((req, res) => res.end('x'));",
    "server.on('session', (s) => setTimeout(() => s.close(), 300));",
    "server.listen(0, '127.0.0.1', () => console.log(server.address().port));"
  ), script)
  web <- processx::process$new(node, script, stdout = "|")
  withr::defer(web$kill())
  web$poll_io(20000)
  web_port <- as.integer(web$read_output_lines())

  # In a process of its own: the defect ends the process instead of failing.
  send <- function(web_port, credentials, api_dir, background) {
    suppressPackageStartupMessages(library(blastula))
    env <- new.env(parent = globalenv())
    env$`%||%` <- rlang::`%||%`
    sys.source(file.path(api_dir, "functions", "mail-transport.R"), env)
    handle <- curl::new_handle(http_version = 5L, noproxy = "*") # HTTP/2 without TLS
    response <- curl::curl_fetch_memory(sprintf("http://127.0.0.1:%d/", web_port), handle)
    Sys.sleep(1)
    deliver <- if (background) env$mail_send_background else env$mail_send_blocking
    deliver(
      compose_email(body = md("Hello")),
      from = "noreply@sysndd.org", to = "ada@example.org", subject = "Welcome", bcc = NULL,
      credentials = credentials
    )
    while (env$.mail_background$pending > 0L) later::run_now(0.1)
    response$http_version
  }
  for (background in c(FALSE, TRUE)) {
    smtp <- fake_smtp("accept")
    version <- run_apart(send, list(web_port, mail_credentials(smtp$port), get_api_dir(), background))
    expect_equal(version, 2)
    expect_length(grep("^Subject: Welcome", smtp$received()), 1)
  }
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
