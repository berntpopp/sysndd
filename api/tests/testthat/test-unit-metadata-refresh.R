library(testthat)
library(mockery)

source_api_file("functions/omim-functions.R", local = FALSE) # ontology_same_meaning()
source_api_file("functions/metadata-refresh.R", local = FALSE)

describe("metadata_with_foreign_key_checks_disabled", {
  it("restores foreign key checks when the callback errors", {
    mock_conn <- structure(list(), class = "MockConnection")
    statements <- character()

    local_mocked_bindings(
      dbExecute = function(conn, statement, ...) {
        statements <<- c(statements, statement)
        1L
      },
      .package = "DBI"
    )

    expect_error(
      metadata_with_foreign_key_checks_disabled(mock_conn, function() {
        stop("simulated refresh failure", call. = FALSE)
      }),
      "simulated refresh failure"
    )

    expect_equal(
      statements,
      c("SET FOREIGN_KEY_CHECKS = 0", "SET FOREIGN_KEY_CHECKS = 1")
    )
  })

  it("restores foreign key checks after a successful callback", {
    mock_conn <- structure(list(), class = "MockConnection")
    statements <- character()

    local_mocked_bindings(
      dbExecute = function(conn, statement, ...) {
        statements <<- c(statements, statement)
        1L
      },
      .package = "DBI"
    )

    result <- metadata_with_foreign_key_checks_disabled(mock_conn, function() "ok")

    expect_equal(result, "ok")
    expect_equal(
      statements,
      c("SET FOREIGN_KEY_CHECKS = 0", "SET FOREIGN_KEY_CHECKS = 1")
    )
  })

  it("surfaces success-path foreign key restoration failures", {
    mock_conn <- structure(list(), class = "MockConnection")
    call_count <- 0L

    local_mocked_bindings(
      dbExecute = function(conn, statement, ...) {
        call_count <<- call_count + 1L
        if (identical(statement, "SET FOREIGN_KEY_CHECKS = 1")) {
          stop("restore failed", call. = FALSE)
        }
        1L
      },
      .package = "DBI"
    )

    expect_error(
      suppressWarnings(metadata_with_foreign_key_checks_disabled(mock_conn, function() "ok")),
      "Failed to restore FOREIGN_KEY_CHECKS"
    )
    expect_true(call_count >= 2L)
  })
})

describe("refresh_disease_ontology_set", {
  it("deletes and inserts ontology rows in a transaction without TRUNCATE", {
    mock_conn <- structure(list(), class = "MockConnection")
    state <- new.env(parent = emptyenv())
    state$statements <- character()
    state$params <- list()
    state$appends <- list()
    state$transaction_used <- FALSE

    local_mocked_bindings(
      dbExecute = function(conn, statement, params = NULL, ...) {
        state$statements <- c(state$statements, statement)
        if (!is.null(params)) {
          state$params <- c(state$params, list(params))
        }
        1L
      },
      dbWithTransaction = function(conn, code) {
        state$transaction_used <- TRUE
        force(code)
      },
      dbAppendTable = function(conn, name, value, ...) {
        state$appends <- c(state$appends, list(list(name = name, rows = nrow(value))))
        TRUE
      },
      dbGetQuery = function(conn, statement, ...) {
        if (grepl("SELECT \\* FROM disease_ontology_set", statement)) {
          current_rows
        } else if (grepl("LEFT JOIN disease_ontology_set", statement)) {
          data.frame(disease_ontology_id_version = character())
        } else {
          data.frame(disease_ontology_id_version = current_rows$disease_ontology_id_version)
        }
      },
      .package = "DBI"
    )

    update_rows <- tibble::tibble(
      disease_ontology_id_version = "OMIM:100001",
      disease_ontology_id = "OMIM:100001",
      disease_ontology_name = "Updated disease",
      disease_ontology_source = "mim2gene",
      disease_ontology_date = as.POSIXct("2026-05-25", tz = "UTC"),
      disease_ontology_is_specific = TRUE,
      hgnc_id = "HGNC:1",
      hpo_mode_of_inheritance_term = "HP:0000006",
      is_active = TRUE
    )
    current_rows <- dplyr::bind_rows(
      dplyr::mutate(update_rows, disease_ontology_id_version = "OMIM:000001"),
      dplyr::mutate(update_rows, disease_ontology_id_version = "OMIM:000002")
    )
    auto_fixes <- tibble::tibble(old_version = "OMIM:000001", new_version = "OMIM:100001")

    result <- refresh_disease_ontology_set(
      conn = mock_conn,
      disease_ontology_set_update = update_rows,
      auto_fixes = auto_fixes
    )

    expect_true(state$transaction_used)
    expect_true(any(grepl("^DELETE FROM disease_ontology_set$", state$statements)))
    expect_false(any(grepl("\\bTRUNCATE\\b", state$statements, ignore.case = TRUE)))
    expect_equal(vapply(state$appends, `[[`, character(1), "name"), c("disease_ontology_set", "disease_ontology_set"))
    expect_equal(vapply(state$appends, `[[`, integer(1), "rows"), c(1L, 1L))
    expect_equal(result$auto_fixes_applied, 1L)
    expect_equal(result$compatibility_rows, 1L)
    expect_equal(state$params[[1]], list("OMIM:000001", "OMIM:100001", "OMIM:000001"))
  })

  it("rolls back real database rows when an auto-fix update fails", {
    # Deliberately NOT with_test_db_transaction(). refresh_disease_ontology_set()
    # opens its OWN transaction on the connection it is handed
    # (metadata-refresh.R -> DBI::dbWithTransaction), exactly as it does in
    # production, where it always receives a dedicated worker connection with no
    # transaction open. An outer BEGIN makes that a NESTED transaction, which
    # RMariaDB rejects -- so this block used to assert "Data too long" and
    # actually receive "Nested transactions not supported", proving nothing. It
    # only ever skipped before #612 gave the test database a real schema.
    #
    # That production transaction is the thing under test: its ROLLBACK is the
    # assertion. So this block owns its own connection, lets the real
    # transaction be real, and cleans its fixture rows up explicitly -- the
    # AGENTS.md "or document why rollback is not possible" exception.
    #
    # Do NOT "fix" this by giving the production helper a SAVEPOINT instead:
    # on the raw autocommit connection production actually passes, a SAVEPOINT
    # would silently buy no atomicity at all.
    skip_if_no_test_db()
    conn <- get_test_db_connection()
    withr::defer(DBI::dbDisconnect(conn))

    required_tables <- c(
      "user",
      "mode_of_inheritance_list",
      "non_alt_loci_set",
      "disease_ontology_set",
      "ndd_entity"
    )
    missing_tables <- required_tables[
      !vapply(required_tables, DBI::dbExistsTable, logical(1), conn = conn)
    ]
    if (length(missing_tables) > 0) {
      skip(paste(
        "Test database schema is not initialized; missing table(s):",
        paste(missing_tables, collapse = ", ")
      ))
    }

    suffix <- as.integer(Sys.time()) %% 100000L
    user_id <- 900000L + suffix
    hgnc_id <- paste0("HGNC:", 9000L + suffix %% 500L)
    old_version <- paste0("OMIM:", 970000L + suffix %% 500L)
    keep_version <- paste0("OMIM:", 980000L + suffix %% 500L)
    new_version <- paste0("OMIM:", 990000L + suffix %% 500L)
    bad_version <- paste0("OMIM:", paste(rep("9", 40), collapse = ""))
    user_name <- paste0("metadata_refresh_", suffix)

    # SAFETY NET: refresh_disease_ontology_set() opens with an unconditional
    # DELETE FROM disease_ontology_set. The assertion below is that its
    # transaction rolls that back -- but if that ever stops holding, this
    # block would wipe a shared table for every later file and every later
    # run. Snapshot first, put back anything that went missing. Registered
    # before the fixture cleanup so it unwinds AFTER it (defer is LIFO), and
    # so restored rows never reference a fixture row we just deleted.
    preexisting_ontology <- DBI::dbGetQuery(conn, "SELECT * FROM disease_ontology_set")
    withr::defer({
      surviving <- DBI::dbGetQuery(
        conn, "SELECT disease_ontology_id_version FROM disease_ontology_set"
      )$disease_ontology_id_version
      lost <- preexisting_ontology[
        !(preexisting_ontology$disease_ontology_id_version %in% surviving), ,
        drop = FALSE
      ]
      if (nrow(lost) > 0) {
        DBI::dbAppendTable(conn, "disease_ontology_set", lost)
      }
    })

    # Fixture cleanup, in FK order (child rows first). Registered BEFORE the
    # rows exist so an error part-way through seeding still cleans up.
    #
    # HP:0000006 is a shared vocabulary term inserted with INSERT IGNORE, so it
    # is removed ONLY when this run created it. Leaving it behind unconditionally
    # put an `is_active = NULL` row into a fresh database -- ambient state a
    # later file could read, and did: test-integration-metadata-vocabulary.R
    # keyed a skip off whether any inheritance term existed at all.
    moi_preexisting <- nrow(DBI::dbGetQuery(
      conn,
      "SELECT 1 FROM mode_of_inheritance_list WHERE hpo_mode_of_inheritance_term = 'HP:0000006'"
    )) > 0
    withr::defer({
      if (!moi_preexisting) {
        DBI::dbExecute(
          conn,
          "DELETE FROM mode_of_inheritance_list WHERE hpo_mode_of_inheritance_term = 'HP:0000006'"
        )
      }
    })
    withr::defer({
      DBI::dbExecute(
        conn, "DELETE FROM ndd_entity WHERE hgnc_id = ?", params = unname(list(hgnc_id))
      )
      DBI::dbExecute(
        conn,
        "DELETE FROM disease_ontology_set WHERE disease_ontology_id_version IN (?, ?, ?)",
        params = unname(list(old_version, keep_version, new_version))
      )
      DBI::dbExecute(
        conn, "DELETE FROM non_alt_loci_set WHERE hgnc_id = ?", params = unname(list(hgnc_id))
      )
      DBI::dbExecute(
        conn, "DELETE FROM user WHERE user_id = ?", params = unname(list(user_id))
      )
    })

    DBI::dbExecute(
      conn,
      "INSERT INTO user (user_id, user_name) VALUES (?, ?)",
      params = unname(list(user_id, user_name))
    )

    DBI::dbExecute(
      conn,
      "INSERT IGNORE INTO mode_of_inheritance_list (hpo_mode_of_inheritance_term) VALUES ('HP:0000006')"
    )
    DBI::dbExecute(
      conn,
      "INSERT INTO non_alt_loci_set (hgnc_id, symbol) VALUES (?, ?)",
      params = unname(list(hgnc_id, paste0("MR", suffix)))
    )
    DBI::dbAppendTable(
      conn,
      "disease_ontology_set",
      tibble::tibble(
        disease_ontology_id_version = c(old_version, keep_version),
        disease_ontology_id = c(old_version, keep_version),
        disease_ontology_name = c("Original old disease", "Original keep disease"),
        disease_ontology_source = "test",
        disease_ontology_date = as.POSIXct("2026-05-25", tz = "UTC"),
        disease_ontology_is_specific = TRUE,
        hgnc_id = hgnc_id,
        hpo_mode_of_inheritance_term = "HP:0000006",
        is_active = TRUE
      )
    )
    DBI::dbExecute(
      conn,
      paste(
        "INSERT INTO ndd_entity",
        "(hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version,",
        "ndd_phenotype, entry_user_id, is_active)",
        "VALUES (?, 'HP:0000006', ?, 1, ?, 1)"
      ),
      params = unname(list(hgnc_id, old_version, user_id))
    )

    update_rows <- tibble::tibble(
      disease_ontology_id_version = new_version,
      disease_ontology_id = new_version,
      disease_ontology_name = "Replacement disease",
      disease_ontology_source = "test",
      disease_ontology_date = as.POSIXct("2026-05-25", tz = "UTC"),
      disease_ontology_is_specific = TRUE,
      hgnc_id = hgnc_id,
      hpo_mode_of_inheritance_term = "HP:0000006",
      is_active = TRUE
    )
    auto_fixes <- tibble::tibble(old_version = old_version, new_version = bad_version)

    expect_error(
      refresh_disease_ontology_set(
        conn = conn,
        disease_ontology_set_update = update_rows,
        auto_fixes = auto_fixes
      ),
      "Data too long|too long|1406"
    )

    remaining <- DBI::dbGetQuery(
      conn,
      paste(
        "SELECT disease_ontology_id_version",
        "FROM disease_ontology_set",
        "WHERE disease_ontology_id_version IN (?, ?)",
        "ORDER BY disease_ontology_id_version"
      ),
      params = unname(list(old_version, keep_version))
    )
    expect_equal(remaining$disease_ontology_id_version, sort(c(old_version, keep_version)))

    fk_checks <- DBI::dbGetQuery(conn, "SELECT @@FOREIGN_KEY_CHECKS AS fk_checks")
    expect_equal(as.integer(fk_checks$fk_checks[[1]]), 1L)
  })
})
