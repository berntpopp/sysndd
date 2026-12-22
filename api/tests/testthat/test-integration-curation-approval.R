# tests/testthat/test-integration-curation-approval.R
#
# Approving and dismissing reviews, statuses and re-reviews against the real
# schema. The invariant behind every test: an entity has at most one live,
# approved review and one live, approved status -- after every statement.

source_curation_write_stack()
genereviews_from_pmid <- function(...) FALSE
db_execute_statement <- curation_checked_statement(db_execute_statement)

# The submit service uses the global pool; send that to the test transaction.
pooled_query <- db_execute_query
db_execute_query <- function(sql, params = list(), conn = NULL) {
  pooled_query(sql, params, conn = conn %||% getOption(".test_db_con"))
}

mock_res <- function() {
  res <- new.env()
  res$status <- 200L
  res
}

pending_review <- function(conn, f, synopsis = "Pending.", ...) {
  curation_insert(
    conn, "ndd_entity_review",
    entity_id = f$entity_id, synopsis = synopsis, review_user_id = f$reviewer,
    is_primary = 0L, review_approved = 0L, ...
  )
}

pending_status <- function(conn, f, category_id = 2L, ...) {
  curation_insert(
    conn, "ndd_entity_status",
    entity_id = f$entity_id, category_id = category_id, status_user_id = f$reviewer,
    is_active = 0L, status_approved = 0L, ...
  )
}

# Submitted re-review linked to a new pending review and status.
submitted_re_review <- function(conn, f) {
  ids <- list(review = pending_review(conn, f), status = pending_status(conn, f))
  DBI::dbExecute(
    conn,
    "UPDATE re_review_entity_connect SET review_id = ?, status_id = ?, re_review_submitted = 1,
       re_review_review_saved = 1, re_review_status_saved = 1 WHERE re_review_entity_id = ?",
    params = list(ids$review, ids$status, f$re_review)
  )
  ids
}

test_that("approving a row replaces the live one and dismisses the other pending rows", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    other <- curation_seed(conn, 880101L)
    other_pending <- pending_status(conn, other)
    loser <- pending_status(conn, f, 3L)
    winner <- pending_status(conn, f, 2L)
    dismissed_earlier <- pending_status(conn, f, 4L, approving_user_id = f$other_reviewer)

    result <- svc_approval_status_approve(winner, f$curator, TRUE, conn)

    expect_equal(result$status, 200)
    expect_equal(result$entry, winner)
    expect_equal(curation_status(conn, winner)$is_active, 1L)
    expect_equal(curation_status(conn, winner)$status_approved, 1L)
    expect_equal(curation_status(conn, winner)$approving_user_id, f$curator)
    old <- curation_status(conn, f$live_status)
    expect_equal(old$is_active, 0L)
    expect_equal(old$status_approved, 1L)
    expect_equal(curation_status(conn, loser)$approving_user_id, f$curator)
    expect_equal(curation_status(conn, loser)$status_approved, 0L)
    expect_equal(curation_status(conn, dismissed_earlier)$approving_user_id, f$other_reviewer)
    # Another entity is not affected.
    expect_true(is.na(curation_status(conn, other_pending)$approving_user_id))
    expect_equal(curation_status(conn, other$live_status)$is_active, 1L)
  })
})

test_that("dismissing a draft leaves the live row and other drafts alone", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    draft <- pending_review(conn, f)
    other_draft <- pending_review(conn, f)
    svc_approval_review_approve(draft, f$curator, FALSE, conn)

    expect_equal(curation_review(conn, draft)$approving_user_id, f$curator)
    expect_equal(curation_review(conn, draft)$review_approved, 0L)
    expect_equal(curation_pending_rows("review", f$entity_id, conn)$id, other_draft)
    expect_equal(curation_review(conn, f$live_review)$is_primary, 1L)
  })
})

test_that("a decision on a row that is no longer pending is refused and changes nothing", {
  skip_if_missing_curation_schema()
  kinds <- list(
    review = list(decide = svc_approval_review_approve, new = pending_review),
    status = list(decide = svc_approval_status_approve, new = pending_status)
  )
  for (kind in names(kinds)) {
    with_test_db_transaction({
      conn <- getOption(".test_db_con")
      f <- curation_seed(conn)
      decide <- kinds[[kind]]$decide
      table <- paste0("ndd_entity_", kind)
      rows <- function() {
        DBI::dbGetQuery(
          conn, sprintf("SELECT * FROM %s WHERE entity_id = ? ORDER BY %s_id", table, kind),
          params = list(f$entity_id)
        )
      }
      older <- kinds[[kind]]$new(conn, f)
      newer <- kinds[[kind]]$new(conn, f)
      decide(newer, f$curator, TRUE, conn)
      waiting <- kinds[[kind]]$new(conn, f)
      before <- rows()
      superseded <- f[[paste0("live_", kind)]]

      # What a page loaded before the first decision still offers.
      for (approve in c(TRUE, FALSE)) {
        expect_error(decide(newer, f$curator, approve, conn), "already approved", class = "error_409")
        expect_error(decide(older, f$curator, approve, conn), "already dismissed", class = "error_409")
        expect_error(
          decide(superseded, f$curator, approve, conn), "already approved", class = "error_409"
        )
      }
      # One stale row refuses the whole request.
      expect_error(decide(c(waiting, newer), f$curator, FALSE, conn), class = "error_409")
      expect_identical(rows(), before)

      expect_equal(decide(waiting, f$curator, FALSE, conn)$status, 200)
    })
  }
})

test_that("unknown ids and two rows of one entity are refused", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    drafts <- c(pending_status(conn, f), pending_status(conn, f))
    expect_error(svc_approval_status_approve(2147483647L, f$curator, TRUE, conn), class = "error_404")
    expect_error(svc_approval_status_approve("abc", f$curator, TRUE, conn), class = "error_400")
    expect_error(svc_approval_status_approve(drafts, f$curator, TRUE, conn), class = "error_400")
    expect_equal(svc_approval_status_approve(drafts[[1L]], f$curator, NA, conn)$status, 400)
    expect_equal(nrow(curation_pending_rows("status", f$entity_id, conn)), 2L)
  })
})

test_that("approve all publishes the newest pending row per entity and reports the rest", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    # Residue of other tests must not take part.
    DBI::dbExecute(conn, "UPDATE ndd_entity_status SET approving_user_id = status_user_id
                           WHERE status_approved = 0 AND approving_user_id IS NULL")
    DBI::dbExecute(conn, "UPDATE ndd_entity_review SET approving_user_id = review_user_id
                           WHERE review_approved = 0 AND approving_user_id IS NULL")
    a <- curation_seed(conn, 880101L)
    b <- curation_seed(conn, 880102L)
    a_old <- pending_status(conn, a, 2L)
    b_only <- pending_status(conn, b, 2L)
    a_new <- pending_status(conn, a, 3L)
    dismissed <- pending_status(conn, b, 4L, approving_user_id = a$curator)

    result <- svc_approval_status_approve("all", a$curator, TRUE, conn)

    expect_setequal(result$entry, c(a_new, b_only))
    expect_equal(result$skipped$status_id, a_old)
    expect_equal(result$skipped$entity_id, a$entity_id)
    expect_equal(result$skipped$approved_status_id, a_new)
    expect_match(result$message, "Dismissed 1 older pending statuses", fixed = TRUE)
    expect_equal(curation_status(conn, a_new)$is_active, 1L)
    expect_equal(curation_status(conn, a_old)$is_active, 0L)
    expect_equal(curation_status(conn, a_old)$approving_user_id, a$curator)
    expect_equal(curation_status(conn, dismissed)$status_approved, 0L)

    r_old <- pending_review(conn, a, "Old.")
    r_new <- pending_review(conn, a, "New.")
    reviews <- svc_approval_review_approve("all", a$curator, TRUE, conn)
    expect_equal(reviews$entry, r_new)
    expect_equal(reviews$skipped$review_id, r_old)
    expect_equal(curation_review(conn, r_new)$is_primary, 1L)

    nothing <- svc_approval_review_approve("all", a$curator, TRUE, conn)
    expect_equal(nothing$status, 200)
    expect_length(nothing$entry, 0L)
  })
})

test_that("a re-review approval touches only the ticked part", {
  skip_if_missing_curation_schema()
  for (part in c("review", "status")) {
    with_test_db_transaction({
      conn <- getOption(".test_db_con")
      f <- curation_seed(conn)
      ids <- submitted_re_review(conn, f)
      result <- svc_re_review_approve(
        f$re_review, status_ok = part == "status", review_ok = part == "review",
        user_id = f$curator, res = mock_res(), pool = conn
      )

      expect_equal(result$review_approved, part == "review")
      expect_equal(result$status_approved, part == "status")
      expect_equal(curation_review(conn, ids$review)$review_approved, as.integer(part == "review"))
      expect_equal(curation_status(conn, ids$status)$status_approved, as.integer(part == "status"))
      # The other part keeps its live row, and its draft still waits for a decision.
      if (part == "review") {
        expect_equal(curation_status(conn, f$live_status)$is_active, 1L)
        expect_equal(curation_status(conn, f$live_status)$status_approved, 1L)
        expect_equal(curation_pending_rows("status", f$entity_id, conn)$id, ids$status)
      } else {
        expect_equal(curation_review(conn, f$live_review)$is_primary, 1L)
        expect_equal(curation_pending_rows("review", f$entity_id, conn)$id, ids$review)
      }
      expect_equal(curation_link(conn, f$re_review)$re_review_approved, 1L)
    })
  }
})

test_that("a part the Reviewer left unchanged never brings a superseded row back", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    ids <- submitted_re_review(conn, f)
    # The Reviewer did not touch the status, and it was replaced meanwhile.
    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET status_id = ? WHERE re_review_entity_id = ?",
      params = list(f$live_status, f$re_review)
    )
    newer <- pending_status(conn, f, 3L)
    svc_approval_status_approve(newer, f$curator, TRUE, conn)
    waiting <- pending_status(conn, f, 4L)

    svc_re_review_approve(f$re_review, TRUE, TRUE, f$curator, mock_res(), conn)

    expect_equal(curation_status(conn, newer)$is_active, 1L)
    expect_equal(curation_status(conn, f$live_status)$is_active, 0L)
    expect_equal(curation_pending_rows("status", f$entity_id, conn)$id, waiting)
    expect_equal(curation_review(conn, ids$review)$is_primary, 1L)
    expect_equal(curation_link(conn, f$re_review)$re_review_approved, 1L)
  })
})

test_that("a dismissed draft is not published through its re-review", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    ids <- submitted_re_review(conn, f)
    # Taken back to the Reviewer, so the decision below leaves the row open.
    set_submitted <- function(value) {
      DBI::dbExecute(
        conn, "UPDATE re_review_entity_connect SET re_review_submitted = ?
               WHERE re_review_entity_id = ?", params = list(value, f$re_review)
      )
    }
    set_submitted(0L)
    newer <- pending_review(conn, f, "Newer.")
    svc_approval_review_approve(newer, f$curator, TRUE, conn)
    expect_equal(curation_link(conn, f$re_review)$re_review_approved, 0L)
    set_submitted(1L)

    expect_error(
      svc_re_review_approve(f$re_review, TRUE, TRUE, f$curator, mock_res(), conn),
      "review .* was already dismissed", class = "error_409"
    )
    expect_equal(curation_review(conn, newer)$is_primary, 1L)
    expect_equal(curation_review(conn, ids$review)$review_approved, 0L)
    # The status part was fine, but nothing of a refused request is stored.
    expect_equal(curation_status(conn, ids$status)$status_approved, 0L)
    expect_equal(curation_link(conn, f$re_review)$re_review_approved, 0L)

    # Way out: save the draft again, which puts it back up for a decision.
    curation_save_review(
      conn, f, "Merged.", review_id = ids$review, user_id = f$curator, user_role = "Curator"
    )
    res <- mock_res()
    svc_re_review_approve(f$re_review, TRUE, TRUE, f$curator, res, conn)
    expect_equal(res$status, 200L)
    expect_equal(curation_review(conn, ids$review)$is_primary, 1L)
  })
})

test_that("approving another draft closes the submitted re-review of the one it dismisses", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    ids <- submitted_re_review(conn, f)
    working <- curation_seed_re_review(conn, f, 990001L, user_id = f$other_reviewer)
    unfinished <- pending_review(conn, f, "Not submitted.")
    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET review_id = ? WHERE re_review_entity_id = ?",
      params = list(unfinished, working)
    )
    newer <- pending_review(conn, f, "Newer.")
    svc_approval_review_approve(newer, f$curator, TRUE, conn)

    expect_equal(curation_review(conn, ids$review)$approving_user_id, f$curator)
    expect_equal(curation_link(conn, f$re_review)$re_review_approved, 1L)
    expect_equal(curation_link(conn, f$re_review)$approving_user_id, f$curator)
    # Somebody still works on this one, and saving it again reopens the draft.
    expect_equal(curation_link(conn, working)$re_review_approved, 0L)
  })
})

test_that("a re-review approval of both parts is all or nothing", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    ids <- submitted_re_review(conn, f)
    approve <- function(status_ok, review_ok, res = mock_res(), id = f$re_review) {
      svc_re_review_approve(id, status_ok, review_ok, f$curator, res, conn)
    }

    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET review_id = NULL WHERE re_review_entity_id = ?",
      params = list(f$re_review)
    )
    expect_error(approve(TRUE, TRUE), class = "error_400")
    expect_equal(curation_status(conn, ids$status)$status_approved, 0L)
    expect_equal(curation_status(conn, f$live_status)$is_active, 1L)

    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET review_id = ? WHERE re_review_entity_id = ?",
      params = list(ids$review, f$re_review)
    )
    for (nothing in list(list(FALSE, FALSE), list(NULL, NULL), list(NA, "maybe"))) {
      expect_error(approve(nothing[[1L]], nothing[[2L]]), class = "error_400")
    }
    expect_error(approve(TRUE, TRUE, id = "abc"), class = "error_400")

    approve("TRUE", "true")
    expect_equal(curation_review(conn, ids$review)$is_primary, 1L)
    expect_equal(curation_status(conn, ids$status)$is_active, 1L)

    # Replaying a finished re-review could undo newer curation.
    expect_error(approve(TRUE, TRUE), "already been approved", class = "error_409")
    res <- mock_res()
    approve(TRUE, TRUE, res, id = 2147483647L)
    expect_equal(res$status, 404L)
  })
})

test_that("Reviewers submit and refuse only what is assigned to them", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    DBI::dbExecute(
      conn, "UPDATE re_review_entity_connect SET re_review_review_saved = 1 WHERE re_review_entity_id = ?",
      params = list(f$re_review)
    )
    submit <- function(user_id, role, value = 1L, id = f$re_review) {
      svc_re_review_submit(list(re_review_entity_id = id, re_review_submitted = value), user_id, role)
    }
    submitted <- function() curation_link(conn, f$re_review)$re_review_submitted

    expect_error(submit(f$other_reviewer, "Reviewer"), class = "error_403")
    expect_error(submit(f$other_reviewer, NULL), class = "error_403")
    expect_error(submit(f$reviewer, "Reviewer", id = 2147483647L), class = "error_404")
    expect_equal(submitted(), 0L)
    submit(f$reviewer, "Reviewer")
    expect_equal(submitted(), 1L)
    # Taking a submission back is a Curator's decision.
    expect_error(submit(f$reviewer, "Reviewer", value = 0L), class = "error_403")
    submit(f$curator, "Curator", value = 0L)
    expect_equal(submitted(), 0L)

    pool <- conn
    environment(svc_re_review_refuse) <- rlang::current_env()
    refuse <- function(user_id, role) svc_re_review_refuse(f$re_review, user_id, role, "too complex")
    expect_error(refuse(f$other_reviewer, "Reviewer"), class = "error_403")
    expect_equal(curation_link(conn, f$re_review)$re_review_refused, 0L)
    refuse(f$reviewer, "Reviewer")
    expect_equal(curation_link(conn, f$re_review)$re_review_refused, 1L)

    # Nobody but a Curator may act on a batch without an assignment.
    unassigned <- curation_seed_re_review(conn, f, f$batch + 1L)
    expect_error(
      svc_re_review_refuse(unassigned, f$reviewer, "Reviewer", NULL), class = "error_403"
    )
    svc_re_review_refuse(unassigned, f$curator, "Curator", NULL)
    expect_equal(curation_link(conn, unassigned)$re_review_refused, 1L)
  })
})

test_that("the queues' newest row ignores dismissed and superseded rows", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    other <- curation_seed(conn, 880101L)
    summary <- function() curation_live_and_newest("status", c(f$entity_id, other$entity_id), conn)

    pending_status(conn, f, 4L, approving_user_id = f$curator)
    expect_equal(summary()$newest_status, c(f$live_status, other$live_status))
    expect_equal(summary()$status_change, c(0, 0))

    draft <- pending_status(conn, f, 3L)
    expect_equal(summary()$newest_status, c(draft, other$live_status))
    expect_equal(summary()$active_status, c(f$live_status, other$live_status))
    expect_equal(summary()$newest_category, c(3L, 1L))
    expect_equal(summary()$status_change, c(1, 0))

    # An entity whose only row is a draft reports the draft as both.
    DBI::dbExecute(conn, "DELETE FROM re_review_entity_connect WHERE entity_id = ?",
                   params = list(f$entity_id))
    DBI::dbExecute(conn, "DELETE FROM ndd_entity_status WHERE status_id = ?",
                   params = list(f$live_status))
    expect_equal(summary()$active_status[[1L]], draft)
    expect_equal(summary()$status_change[[1L]], 0)
    expect_equal(nrow(curation_live_and_newest("review", integer(), conn)), 0L)
    expect_named(
      curation_live_and_newest("review", f$entity_id, conn),
      c("entity_id", "active_review", "newest_review", "review_change")
    )
  })
})
