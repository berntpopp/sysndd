# tests/testthat/test-integration-re-review-batches.R
#
# Life cycle of a re-review batch against the real schema: create, assign,
# archive, recalculate, reassign, and what the batch overview shows.

library(dplyr)

source_curation_write_stack()
source_api_file("functions/filter-parser.R", local = FALSE)
source_api_file("functions/filter-apply.R", local = FALSE)
source_api_file("services/re-review-query-endpoint-service.R", local = FALSE)

# Everything runs inside the test's own transaction: services that use the
# global pool get the test connection, and their transactions become savepoints.
pooled_query <- db_execute_query
pooled_statement <- db_execute_statement
db_execute_query <- function(sql, params = list(), conn = NULL) {
  pooled_query(sql, params, conn = conn %||% getOption(".test_db_con"))
}
db_execute_statement <- function(sql, params = list(), conn = NULL) {
  pooled_statement(sql, params, conn = conn %||% getOption(".test_db_con"))
}
db_with_transaction <- function(code, pool_obj = NULL) {
  db_with_savepoint_or_transaction(pool_obj, "batch_test", code)
}
dw <- list(base_url = "http://localhost")
email_batch_assigned <- function(...) "mail"
send_noreply_email <- function(...) NULL

mock_res <- function() {
  res <- new.env()
  res$status <- 200L
  res
}

# Three public entities without any re-review.
seed_entities <- function(conn) {
  ids <- 880201:880203
  for (id in ids) {
    curation_seed(conn, id)
    curation_publish_entity(conn, id)
  }
  DBI::dbExecute(conn, "DELETE FROM re_review_assignment")
  DBI::dbExecute(conn, "DELETE FROM re_review_entity_connect")
  ids
}

by_ids <- function(ids) list(entity_ids = as.integer(ids))

batch_rows <- function(conn, batch_id) {
  DBI::dbGetQuery(
    conn, "SELECT * FROM re_review_entity_connect WHERE re_review_batch = ? ORDER BY entity_id",
    params = list(batch_id)
  )
}

test_that("a batch keeps its name, and a batch nobody could fill is not created", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)

    named <- batch_create(by_ids(ids[[1L]]), 880002L, "Epilepsy genes", conn)
    unnamed <- batch_create(by_ids(ids[[2L]]), 880003L, NULL, conn)
    expect_equal(named$status, 200)
    expect_equal(named$entry$entity_count, 1L)

    overview <- svc_re_review_assignment_table_endpoint(conn)
    expect_equal(
      overview$batch_name[overview$re_review_batch == named$entry$batch_id], "Epilepsy genes"
    )
    expect_match(
      overview$batch_name[overview$re_review_batch == unnamed$entry$batch_id], "^Batch 2"
    )

    refused <- batch_create(by_ids(2147483647L), 880002L, "Nothing in it", conn)
    expect_equal(refused$status, 400)
    expect_equal(
      DBI::dbGetQuery(conn, "SELECT COUNT(*) AS n FROM re_review_batch_info
                              WHERE batch_name = 'Nothing in it'")$n,
      0L
    )
  })
})

test_that("a batch number that is taken twice in a row is a 409, other errors stay errors", {
  skip_if_missing_curation_schema()
  test_env <- environment(batch_create)
  real_insert <- re_review_batch_insert
  withr::defer(assign("re_review_batch_insert", real_insert, envir = test_env))
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    attempts <- 0L
    fail_with <- function(message, times) {
      attempts <<- 0L
      assign("re_review_batch_insert", function(...) {
        attempts <<- attempts + 1L
        if (attempts <= times) stop(message)
        real_insert(...)
      }, envir = test_env)
    }
    taken <- "Duplicate entry '7' for key 're_review_batch_info.PRIMARY' [1062]"
    creators <- list(
      function() batch_create(by_ids(ids), NULL, "Busy", conn),
      function() entity_assign(ids, 880002L, "Busy", conn)
    )
    for (create in creators) {
      fail_with(taken, times = 2L)
      expect_equal(create()$status, 409)
      expect_equal(attempts, 2L)
      fail_with("Data too long for column 'batch_name'", times = 2L)
      expect_error(create(), "Data too long")
      expect_equal(attempts, 1L)
    }
    fail_with(taken, times = 1L)
    created <- creators[[2L]]()
    expect_equal(created$status, 200)
    expect_equal(nrow(batch_rows(conn, created$entry$batch_id)), length(ids))
  })
})

test_that("a batch with two Reviewers lists each entity once", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    batch <- entity_assign(ids, 880002L, "Shared", conn)$entry$batch_id
    # The second Reviewer is assigned twice, which nothing in the table forbids.
    for (user in c(880003L, 880003L)) {
      curation_insert(conn, "re_review_assignment", user_id = user, re_review_batch = batch)
    }
    table <- function(curate = FALSE, refused = FALSE, user = 880003L) {
      svc_re_review_table_query("", curate, refused, user, conn)
    }
    expected <- sort(batch_rows(conn, batch)$re_review_entity_id)

    for (user in 880002:880003) expect_equal(table(user = user)$re_review_entity_id, expected)
    expect_equal(nrow(table(user = 880001L)), 0L)
    # Assignment columns are not part of the response.
    expect_false(any(c("user_id", "assignment_id") %in% names(table())))

    # One row per assignment here, each with the totals of the batch.
    overview <- svc_re_review_assignment_table_endpoint(conn)
    overview <- overview[overview$re_review_batch == batch, ]
    expect_equal(sort(overview$user_id), c(880002L, 880003L, 880003L))
    expect_false(anyDuplicated(overview$assignment_id) > 0L)
    expect_equal(as.integer(overview$entity_count), rep(length(ids), 3L))

    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET re_review_submitted = 1 WHERE re_review_batch = ?",
      params = list(batch)
    )
    expect_equal(table(curate = TRUE)$re_review_entity_id, expected)
    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET re_review_refused = 1 WHERE re_review_batch = ?",
      params = list(batch)
    )
    expect_equal(table(refused = TRUE)$re_review_entity_id, expected)
  })
})

test_that("the batch overview also lists batches that wait for an assignment", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    create <- function(id, name, user = NULL) {
      batch_create(by_ids(id), user, name, conn)$entry$batch_id
    }
    waiting <- create(ids[[1L]], "Waiting")
    archived <- create(ids[[2L]], "Archived")
    batch_archive(archived, 880001L, conn)
    assigned <- create(ids[[2L]], "Assigned", 880002L)
    finished <- create(ids[[3L]], "Finished")
    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET re_review_approved = 1 WHERE re_review_batch = ?",
      params = list(finished)
    )

    overview <- svc_re_review_assignment_table_endpoint(conn)
    expect_named(overview, c(
      "assignment_id", "user_id", "user_name", "re_review_batch", "batch_name",
      "re_review_review_saved", "re_review_status_saved", "re_review_submitted",
      "re_review_approved", "entity_count"
    ))
    # The unassigned ones come last.
    expect_equal(overview$re_review_batch, c(assigned, waiting))
    expect_equal(overview$user_id, c(880002L, NA))
    expect_equal(overview$batch_name, c("Assigned", "Waiting"))
    expect_equal(as.integer(overview$entity_count), c(1L, 1L))

    # The route must send null, not the text "NA", for the missing user.
    source_lines <- readLines(file.path(get_api_dir(), "endpoints", "re_review_endpoints.R"))
    route <- grep("@get assignment_table", source_lines, fixed = TRUE)
    serializers <- grep("@serializer", source_lines, fixed = TRUE)
    expect_match(source_lines[max(serializers[serializers < route])], 'na="null"', fixed = TRUE)
  })
})

test_that("an archived batch is never handed out, reassigned or recalculated", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    first <- batch_create(by_ids(ids[[1L]]), NULL, "first", conn)$entry$batch_id
    second <- batch_create(by_ids(ids[[2L]]), NULL, "second", conn)$entry$batch_id
    expect_equal(re_review_next_open_batch(conn), first)

    expect_equal(batch_archive(first, 880001L, conn)$status, 200)
    expect_equal(re_review_next_open_batch(conn), second)
    expect_equal(nrow(batch_rows(conn, first)), 1L)
    info <- DBI::dbGetQuery(
      conn, "SELECT * FROM re_review_batch_info WHERE re_review_batch = ?", params = list(first)
    )
    expect_equal(info$archived_by, 880001L)
    expect_false(is.na(info$archived_at))
    # Archiving again keeps who did it first.
    batch_archive(first, 880002L, conn)
    expect_equal(re_review_batch_state(first, conn)$archived, TRUE)
    expect_equal(
      DBI::dbGetQuery(conn, "SELECT archived_by FROM re_review_batch_info WHERE re_review_batch = ?",
                      params = list(first))$archived_by,
      880001L
    )

    expect_equal(batch_reassign(first, 880002L, conn)$status, 409)
    expect_equal(
      batch_recalculate(first, list(status_filter = 1L), conn)$status, 409
    )
    expect_equal(nrow(batch_rows(conn, first)), 1L)

    # "Assign next batch" follows the same rule and says so when none is left.
    res <- mock_res()
    assigned <- svc_re_review_batch_assign(880002L, res, conn)
    expect_equal(assigned$batch_number, second)
    expect_true(assigned$email_sent)
    svc_re_review_batch_assign(880002L, res, conn)
    expect_equal(res$status, 409)
    expect_equal(batch_archive(2147483647L, 880001L, conn)$status, 404)
  })
})

test_that("a mail problem does not undo or hide a stored batch assignment", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    batch <- batch_create(by_ids(ids[[1L]]), NULL, "mail", conn)$entry$batch_id
    res <- mock_res()

    working_mail <- send_noreply_email
    send_noreply_email <<- function(...) stop("smtp down")
    result <- tryCatch(
      svc_re_review_batch_assign(880002L, res, conn),
      finally = send_noreply_email <<- working_mail
    )

    expect_equal(res$status, 200L)
    expect_equal(result$batch_number, batch)
    expect_false(result$email_sent)
    expect_equal(result$email_error, "smtp down")
    expect_match(result$message, "could not be notified")
    assigned <- DBI::dbGetQuery(conn, "SELECT user_id, re_review_batch FROM re_review_assignment")
    expect_equal(assigned$re_review_batch, batch)
    expect_equal(assigned$user_id, 880002L)
  })
})

test_that("a finished, submitted or refused batch is not handed out as new work", {
  skip_if_missing_curation_schema()
  for (column in c("re_review_approved", "re_review_submitted", "re_review_refused")) {
    with_test_db_transaction({
      conn <- getOption(".test_db_con")
      ids <- seed_entities(conn)
      done <- batch_create(by_ids(ids[[1L]]), NULL, "done", conn)$entry$batch_id
      DBI::dbExecute(
        conn, paste("UPDATE re_review_entity_connect SET", column, "= 1 WHERE re_review_batch = ?"),
        params = list(done)
      )
      expect_true(is.na(re_review_next_open_batch(conn)), info = column)
    })
  }
})

test_that("recalculating never destroys work or leaves a batch empty", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    batch <- batch_create(by_ids(ids[[1L]]), NULL, "batch", conn)$entry$batch_id

    before <- batch_rows(conn, batch)
    nothing <- batch_recalculate(batch, list(disease_id = "OMIM:000000"), conn)
    expect_equal(nothing$status, 400)
    expect_identical(batch_rows(conn, batch), before)

    ok <- batch_recalculate(batch, list(disease_id = paste0("OMIM:", ids[[3L]])), conn)
    expect_equal(ok$status, 200)
    expect_equal(batch_rows(conn, batch)$entity_id, ids[[3L]])

    # Unassigned, but somebody has already worked on it.
    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET re_review_review_saved = 1
              WHERE re_review_batch = ?", params = list(batch)
    )
    expect_equal(batch_recalculate(batch, list(status_filter = 1L), conn)$status, 409)
    expect_equal(batch_rows(conn, batch)$re_review_review_saved, 1L)

    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET re_review_review_saved = 0
              WHERE re_review_batch = ?", params = list(batch)
    )
    batch_reassign(batch, 880002L, conn)
    expect_equal(batch_recalculate(batch, list(status_filter = 1L), conn)$status, 409)
    expect_equal(batch_recalculate(2147483647L, list(status_filter = 1L), conn)$status, 404)
  })
})

test_that("assigning entities checks them before it creates anything", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    ids <- seed_entities(conn)
    assign_entities <- function(entity_ids) entity_assign(entity_ids, 880002L, "picked", conn)

    unknown <- assign_entities(c(ids[[1L]], 2147483647L))
    expect_equal(unknown$status, 400)
    expect_match(unknown$message, "2147483647")
    expect_equal(assign_entities(c(ids[[1L]], NA))$status, 400)

    ok <- assign_entities(c(ids[[1L]], ids[[1L]], ids[[2L]]))
    expect_equal(ok$status, 200)
    expect_equal(batch_rows(conn, ok$entry$batch_id)$entity_id, ids[1:2])
    expect_false(anyNA(batch_rows(conn, ok$entry$batch_id)$review_id))

    taken <- assign_entities(ids[2:3])
    expect_equal(taken$status, 409)
    expect_match(taken$message, as.character(ids[[2L]]))
    # Archiving the batch frees its entities.
    batch_archive(ok$entry$batch_id, 880001L, conn)
    expect_equal(assign_entities(ids[2:3])$status, 200)
  })
})
