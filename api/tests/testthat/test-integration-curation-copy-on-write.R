# tests/testthat/test-integration-curation-copy-on-write.R
#
# An edit never touches an approved review or status. It becomes a pending draft
# that only a Curator can publish. Runs the real services against the real
# schema; only the GeneReviews lookup is stubbed.

source_curation_write_stack()
genereviews_from_pmid <- function(...) FALSE

saved_id <- function(result) as.integer(result$entry$review_id[[1L]])

test_that("a Reviewer's save leaves the approved review and everything connected to it untouched", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    before <- curation_review_content(conn, f$live_review)

    result <- curation_save_review(conn, f, "Reviewer's proposal.")

    expect_identical(result$status, 200L)
    draft_id <- saved_id(result)
    expect_false(draft_id == f$live_review)
    expect_identical(curation_review_content(conn, f$live_review), before)

    draft <- curation_review_content(conn, draft_id)
    expect_equal(draft$review$synopsis, "Reviewer's proposal.")
    expect_equal(draft$review$is_primary, 0L)
    expect_equal(draft$review$review_approved, 0L)
    expect_true(is.na(draft$review$approving_user_id))
    expect_equal(draft$review$review_user_id, f$reviewer)
    # The client sent no comment, so the draft starts from the approved one.
    expect_equal(draft$review$comment, "approved comment")
    expect_equal(draft$publications$publication_id, f$publication_2)
    expect_equal(draft$phenotypes$phenotype_id, f$phenotype_2)
    expect_equal(draft$variation$vario_id, f$vario_2)

    link <- curation_link(conn, f$re_review)
    expect_equal(link$review_id, draft_id)
    expect_equal(link$re_review_review_saved, 1L)
    expect_equal(link$status_id, f$live_status)
  })
})

test_that("a Reviewer's status save leaves the approved status untouched", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    before <- curation_status(conn, f$live_status)

    result <- curation_save_status(conn, f, list(
      status_id = f$live_status, entity_id = f$entity_id, category_id = 4L, comment = "It's refuted"
    ))

    expect_identical(result$status, 200L)
    expect_false(result$entry == f$live_status)
    expect_identical(curation_status(conn, f$live_status), before)
    draft <- curation_status(conn, result$entry)
    expect_equal(draft$category_id, 4L)
    expect_equal(draft$comment, "It's refuted")
    expect_equal(draft$is_active, 0L)
    expect_equal(draft$status_approved, 0L)
    expect_equal(draft$status_user_id, f$reviewer)
    link <- curation_link(conn, f$re_review)
    expect_equal(link$status_id, result$entry)
    expect_equal(link$re_review_status_saved, 1L)
    expect_equal(link$review_id, f$live_review)
  })
})

test_that("saving again updates the same draft, also from a tab that still sends the live id", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    count_reviews <- function() {
      DBI::dbGetQuery(
        conn, "SELECT COUNT(*) AS n FROM ndd_entity_review WHERE entity_id = ?",
        params = list(f$entity_id)
      )$n
    }

    first <- saved_id(curation_save_review(conn, f, "First."))
    with_returned_id <- saved_id(curation_save_review(conn, f, "Second.", review_id = first))
    from_stale_tab <- saved_id(curation_save_review(conn, f, "Third.", publications = character()))

    expect_equal(with_returned_id, first)
    expect_equal(from_stale_tab, first)
    expect_equal(count_reviews(), 2L)
    draft <- curation_review_content(conn, first)
    expect_equal(draft$review$synopsis, "Third.")
    # An empty list is a removal, not "leave as is".
    expect_equal(nrow(draft$publications), 0L)
    expect_equal(nrow(draft$phenotypes), 1L)

    status_1 <- curation_save_status(conn, f, list(status_id = f$live_status, category_id = 2L))$entry
    status_2 <- curation_save_status(conn, f, list(status_id = f$live_status, category_id = 3L))$entry
    expect_equal(status_2, status_1)
    expect_equal(curation_status(conn, status_1)$category_id, 3L)
  })
})

test_that("apostrophes and quotes survive any number of saves unchanged", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    text <- "Patient's gait; 5'-UTR; \"quoted\"; O''Brien; back\\slash"
    id <- f$live_review
    for (i in 1:3) id <- saved_id(curation_save_review(conn, f, text, review_id = id))
    expect_identical(curation_review(conn, id)$synopsis, text)
    created <- saved_id(curation_save_review(
      conn, f, text, method = "POST", user_role = "Curator", re_review = FALSE
    ))
    expect_identical(curation_review(conn, created)$synopsis, text)
  })
})

test_that("only the re-review being worked on is linked and marked as saved", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    finished <- curation_seed_re_review(conn, f, f$batch + 1L, user_id = f$reviewer, approved = 1L)
    unassigned <- curation_seed_re_review(conn, f, f$batch + 2L)
    elsewhere <- curation_seed_re_review(conn, f, f$batch + 3L, user_id = f$other_reviewer)
    others <- c(finished, unassigned, elsewhere)
    before <- lapply(others, function(id) curation_link(conn, id))

    curation_save_review(conn, f, "Draft.")
    curation_save_status(conn, f, list(status_id = f$live_status, category_id = 2L))

    expect_identical(lapply(others, function(id) curation_link(conn, id)), before)
    expect_equal(curation_link(conn, f$re_review)$re_review_review_saved, 1L)

    # A Curator can name the row when the entity is in several open batches.
    result <- curation_save_review(
      conn, f, "For the other batch.", user_id = f$curator, user_role = "Curator",
      re_review_entity_id = elsewhere
    )
    expect_equal(curation_link(conn, elsewhere)$review_id, saved_id(result))
    expect_error(
      curation_save_review(
        conn, f, "x", user_id = f$curator, user_role = "Curator", re_review_entity_id = finished
      ),
      class = "error_404"
    )
  })
})

test_that("a Reviewer cannot write outside their own drafts and assignments", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    draft <- saved_id(curation_save_review(conn, f, "Mine."))
    status_draft <- curation_save_status(
      conn, f, list(status_id = f$live_status, category_id = 2L)
    )$entry
    as_other <- function(...) {
      curation_save_review(conn, f, "Not mine.", user_id = f$other_reviewer, ...)
    }

    expect_error(as_other(), class = "error_403")
    expect_error(as_other(re_review = FALSE), class = "error_403")
    expect_error(as_other(review_id = draft, re_review = FALSE), class = "error_403")
    # No assignment is needed to know that the approved record is off limits.
    expect_error(curation_save_review(conn, f, "x", re_review = FALSE), class = "error_403")
    # A caller without a known role gets the Reviewer rules.
    expect_error(as_other(review_id = draft, re_review = FALSE, user_role = NULL), class = "error_403")
    for (re_review in c(TRUE, FALSE)) {
      expect_error(
        curation_save_status(
          conn, f, list(status_id = status_draft, category_id = 4L),
          user_id = f$other_reviewer, re_review = re_review
        ),
        class = "error_403"
      )
    }
    expect_equal(curation_review(conn, draft)$synopsis, "Mine.")
    expect_equal(curation_status(conn, status_draft)$category_id, 2L)

    # Reassigning the batch hands over the draft.
    batch_reassign(f$batch, f$other_reviewer, conn)
    expect_equal(saved_id(as_other(review_id = draft)), draft)
    # A Curator may edit any draft.
    curator_save <- curation_save_review(
      conn, f, "Curator edit.", review_id = draft, user_id = f$curator, user_role = "Curator",
      re_review = FALSE
    )
    expect_equal(saved_id(curator_save), draft)
    # Editing does not take over authorship.
    expect_equal(curation_review(conn, draft)$review_user_id, f$reviewer)
  })
})

test_that("a Reviewer may edit a colleague's draft of their open re-review from any page", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    draft <- saved_id(curation_save_review(
      conn, f, "By the Curator.", user_id = f$curator, user_role = "Curator"
    ))
    save <- function(user_id) {
      curation_save_review(
        conn, f, "Corrected.", review_id = draft, user_id = user_id, re_review = FALSE
      )
    }
    expect_error(save(f$other_reviewer), class = "error_403")
    expect_equal(saved_id(save(f$reviewer)), draft)
    expect_equal(curation_review(conn, draft)$synopsis, "Corrected.")
  })
})

test_that("without a re-review id the save goes to the submitted draft's row, else to the caller's own", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    second <- curation_seed_re_review(conn, f, 990001L, user_id = f$reviewer)
    curators <- curation_seed_re_review(conn, f, 990002L, user_id = f$curator)
    draft <- saved_id(curation_save_review(conn, f, "Second.", re_review_entity_id = second))

    # The first row is older, but the submitted draft belongs to the second.
    curation_save_review(conn, f, "Second again.", review_id = draft)
    expect_equal(curation_link(conn, f$re_review)$re_review_review_saved, 0L)
    expect_equal(curation_link(conn, second)$review_id, draft)

    # Two rows still show the live review; the Curator works on their own.
    own <- saved_id(curation_save_review(
      conn, f, "Curator's.", user_id = f$curator, user_role = "Curator"
    ))
    expect_equal(curation_link(conn, curators)$review_id, own)
    expect_equal(curation_link(conn, f$re_review)$review_id, f$live_review)
    expect_equal(curation_link(conn, f$re_review)$re_review_review_saved, 0L)
  })
})

test_that("a Reviewer cannot start a review or status outside an assigned re-review", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    rows <- function() {
      DBI::dbGetQuery(conn, "SELECT
        (SELECT COUNT(*) FROM ndd_entity_review WHERE entity_id = ?) AS reviews,
        (SELECT COUNT(*) FROM ndd_entity_status WHERE entity_id = ?) AS statuses",
        params = list(f$entity_id, f$entity_id))
    }
    before <- rows()
    status <- list(entity_id = f$entity_id, category_id = 2L)
    review <- function(...) curation_save_review(conn, f, "Injected.", method = "POST", ...)
    status_as <- function(...) curation_save_status(conn, f, status, method = "POST", ...)

    # Not assigned at all, with and without claiming a re-review.
    for (re_review in c(FALSE, TRUE)) {
      expect_error(review(user_id = f$other_reviewer, re_review = re_review), class = "error_403")
      expect_error(status_as(user_id = f$other_reviewer, re_review = re_review), class = "error_403")
    }
    # The assignee has to name the re-review, or the draft would not belong to it.
    expect_error(review(re_review = FALSE), class = "error_403")
    expect_error(status_as(re_review = FALSE), class = "error_403")
    # An unknown role has no more rights than a Reviewer.
    expect_error(review(user_role = NULL, re_review = FALSE), class = "error_403")
    expect_error(status_as(user_role = NULL, re_review = FALSE), class = "error_403")
    expect_equal(rows(), before)

    expect_equal(review()$status, 200L)
    expect_equal(status_as()$status, 200L)
    for (role in c("Curator", "Administrator")) {
      expect_equal(review(user_id = f$curator, user_role = role, re_review = FALSE)$status, 200L)
      expect_equal(status_as(user_id = f$curator, user_role = role, re_review = FALSE)$status, 200L)
    }
  })
})

test_that("a status body cannot publish itself", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    forged <- list(
      entity_id = f$entity_id, category_id = 4L, is_active = 1L, status_approved = 1L,
      approving_user_id = f$curator, status_user_id = f$curator, status_user_name = NULL
    )
    # From the re-review, the only place where a Reviewer may start a status.
    created <- curation_save_status(conn, f, forged, method = "POST")$entry
    updated <- curation_save_status(
      conn, f, c(forged, list(status_id = created)), re_review = FALSE
    )$entry
    for (id in c(created, updated)) {
      row <- curation_status(conn, id)
      expect_equal(row$is_active, 0L)
      expect_equal(row$status_approved, 0L)
      expect_true(is.na(row$approving_user_id))
      expect_equal(row$status_user_id, f$reviewer)
    }
  })
})

test_that("status edits store the comment and refuse bad input", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    draft <- curation_save_status(conn, f, list(status_id = f$live_status, category_id = 2L))$entry
    # Left out on the first save, so it came from the approved status.
    expect_equal(curation_status(conn, draft)$comment, "approved status comment")

    # The edit form sends display fields and an explicit null entity_id.
    curation_save_status(conn, f, list(
      status_id = draft, entity_id = NULL, comment = "why I propose this", status_user_name = "x"
    ))
    expect_equal(curation_status(conn, draft)$comment, "why I propose this")
    expect_equal(curation_status(conn, draft)$category_id, 2L)

    save <- function(...) curation_save_status(conn, f, list(...))
    expect_error(save(status_id = 2147483647L, category_id = 2L), class = "error_404")
    expect_error(save(category_id = 2L), class = "error_400")
    expect_error(save(status_id = draft), class = "error_400")
    expect_error(save(status_id = draft, category_id = 99L), class = "error_400")
    expect_error(save(status_id = draft, entity_id = 1L, category_id = 2L), class = "error_400")
  })
})

test_that("a null comment keeps the stored comment", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    draft <- saved_id(curation_save_review(conn, f, "One.", extra = list(comment = "note")))
    curation_save_review(conn, f, "Two.", review_id = draft, extra = list(comment = NULL))
    expect_equal(curation_review(conn, draft)$comment, "note")
    curation_save_review(conn, f, "Three.", review_id = draft, extra = list(comment = ""))
    expect_equal(curation_review(conn, draft)$comment, "")
  })
})

test_that("a dismissed draft that is edited again is decided on again", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    before <- curation_review_content(conn, f$live_review)
    draft <- saved_id(curation_save_review(conn, f, "Proposal."))
    svc_approval_review_approve(draft, f$curator, FALSE, conn)

    # Dismissing the proposal is the end of it: the public text never moved.
    expect_identical(curation_review_content(conn, f$live_review), before)
    expect_false(draft %in% curation_pending_rows("review", f$entity_id, conn)$id)

    again <- saved_id(curation_save_review(conn, f, "Better proposal.", review_id = draft))
    expect_equal(again, draft)
    expect_true(draft %in% curation_pending_rows("review", f$entity_id, conn)$id)
  })
})

test_that("provenance: a draft confirms but only the approval rejects", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    curation_insert(
      conn, "variation_ontology_assertion",
      entity_id = f$entity_id, vario_id = f$vario_id, modifier_id = 1L, state = "active_unconfirmed"
    )
    state <- function() {
      DBI::dbGetQuery(
        conn, "SELECT state FROM variation_ontology_assertion WHERE entity_id = ? AND vario_id = ?",
        params = list(f$entity_id, f$vario_id)
      )$state
    }
    # The draft drops the term, the live review still serves it.
    draft <- saved_id(curation_save_review(conn, f, "Draft without the term."))
    expect_equal(state(), "active_unconfirmed")

    svc_approval_review_approve(draft, f$curator, TRUE, conn)
    expect_equal(state(), "rejected")
  })
})

test_that("provenance: a Reviewer without the assignment changes nothing public", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    terms <- c(f$vario_id, f$vario_2, "VariO:8803")
    DBI::dbExecute(conn, "INSERT IGNORE INTO variation_ontology_list (vario_id) VALUES ('VariO:8803')")
    states <- c("active_unconfirmed", "suggested", "rejected")
    for (i in seq_along(terms)) {
      curation_insert(
        conn, "variation_ontology_assertion",
        entity_id = f$entity_id, vario_id = terms[[i]], modifier_id = 1L, state = states[[i]]
      )
    }
    assertions <- function() {
      DBI::dbGetQuery(
        conn, "SELECT vario_id, state, confirmed_by FROM variation_ontology_assertion
               WHERE entity_id = ? ORDER BY vario_id", params = list(f$entity_id)
      )
    }
    # Every term submitted: the first one confirmed, the others as plain terms.
    save_terms <- function(user_id, user_role, re_review, review_id = f$live_review) {
      saved_id(svc_review_write(
        "PUT", list(entity_id = f$entity_id, review_id = review_id, synopsis = "Draft."),
        variation_ontology = data.frame(
          vario_id = terms, modifier_id = 1L, provenance_action = c("confirm", NA, NA)
        ),
        re_review = re_review, review_user_id = user_id, user_role = user_role, db = conn
      ))
    }
    before <- assertions()

    # A draft of their own that no longer belongs to an open re-review.
    draft <- curation_insert(
      conn, "ndd_entity_review", entity_id = f$entity_id, synopsis = "Old draft.",
      review_user_id = f$other_reviewer, is_primary = 0L, review_approved = 0L
    )
    save_terms(f$other_reviewer, "Reviewer", re_review = FALSE, review_id = draft)
    expect_identical(assertions(), before)
    expect_equal(curation_review_content(conn, draft)$variation$vario_id, terms)

    # The approval publishes the terms, so their evidence becomes visible, but
    # it stays unconfirmed.
    DBI::dbExecute(conn, "SAVEPOINT saved_draft")
    svc_approval_review_approve(draft, f$curator, TRUE, conn)
    expect_equal(assertions()$state, rep("active_unconfirmed", 3L))
    expect_true(all(is.na(assertions()$confirmed_by)))
    DBI::dbExecute(conn, "ROLLBACK TO SAVEPOINT saved_draft")

    for (who in list(
      list(id = f$reviewer, role = "Reviewer", re_review = TRUE),
      list(id = f$curator, role = "Curator", re_review = FALSE)
    )) {
      save_terms(who$id, who$role, re_review = who$re_review)
      expect_equal(assertions()$state, rep("confirmed", 3L))
      expect_equal(assertions()$confirmed_by, rep(who$id, 3L))
      DBI::dbExecute(conn, "ROLLBACK TO SAVEPOINT saved_draft")
    }
  })
})

test_that("a direct approval publishes the edit in the same request", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    review <- saved_id(curation_save_review(
      conn, f, "Published.", user_id = f$curator, user_role = "Curator", re_review = FALSE,
      direct_approval = TRUE
    ))
    status <- curation_save_status(
      conn, f, list(status_id = f$live_status, category_id = 3L),
      user_id = f$curator, user_role = "Curator", re_review = FALSE, direct_approval = TRUE
    )$entry

    expect_equal(curation_review(conn, review)$is_primary, 1L)
    expect_equal(curation_review(conn, review)$review_approved, 1L)
    expect_equal(curation_status(conn, status)$is_active, 1L)
    old_review <- curation_review(conn, f$live_review)
    old_status <- curation_status(conn, f$live_status)
    expect_equal(old_review$is_primary, 0L)
    expect_equal(old_status$is_active, 0L)
    # The superseded text stays in the history as it was approved.
    expect_equal(old_review$synopsis, "Approved text.")
    expect_equal(old_status$category_id, 1L)
  })
})

test_that("a failure after the draft was created leaves no trace", {
  skip_if_missing_curation_schema()
  with_test_db_transaction({
    conn <- getOption(".test_db_con")
    f <- curation_seed(conn)
    link <- curation_link(conn, f$re_review)
    expect_error(
      curation_save_review(conn, f, "Lost.", mutation_fn = function(prepared, txn_conn, ...) {
        review_write_mutate(prepared, txn_conn, ...)
        stop("late failure")
      }),
      "late failure"
    )
    expect_equal(nrow(curation_pending_rows("review", f$entity_id, conn)), 0L)
    expect_identical(curation_link(conn, f$re_review), link)
  })
})
