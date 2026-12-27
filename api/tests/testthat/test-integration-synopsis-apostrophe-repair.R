# tests/testthat/test-integration-synopsis-apostrophe-repair.R
#
# db/updates/repair_synopsis_apostrophes.R against the real schema. The script
# opens its own connection and transaction, so the fixture is committed and
# removed again.

repair_path <- file.path(get_api_dir(), "..", "db", "updates", "repair_synopsis_apostrophes.R")
if (file.exists(repair_path)) {
  source(repair_path, local = TRUE)
}

skip_if_no_repair_script <- function() {
  if (!file.exists(repair_path)) skip("db/updates is not available here")
}

test_that("only texts whose every run was doubled are repaired", {
  skip_if_no_repair_script()
  cases <- c(
    "Patient's" = "ok",
    "Patient''s" = "repair",
    "Patient''''s 5''-UTR" = "repair",
    "Patient''s mother's" = "ambiguous",
    "three '''" = "ambiguous",
    "six ''''''" = "ambiguous",
    "no apostrophe" = "ok"
  )
  expect_equal(classify_synopsis(names(cases)), unname(cases))
  expect_equal(classify_synopsis(NA_character_), "ok")
  expect_equal(repair_synopsis("Patient''''s 5''-UTR"), "Patient's 5'-UTR")
})

test_that("the script reports by default and writes only with --apply", {
  skip_if_no_repair_script()
  skip_if_missing_curation_schema()
  con <- get_test_db_connection()
  entity_id <- 880400L
  cleanup <- function() {
    for (table in c("ndd_entity_review", "ndd_entity")) {
      DBI::dbExecute(con, paste("DELETE FROM", table, "WHERE entity_id = ?"), params = list(entity_id))
    }
    DBI::dbExecute(con, "DELETE FROM `user` WHERE user_id = 880001")
  }
  cleanup()
  withr::defer({
    cleanup()
    DBI::dbDisconnect(con)
  })
  DBI::dbExecute(con, "INSERT INTO `user` (user_id, user_name) VALUES (880001, 'repair-test')")
  curation_insert(con, "ndd_entity", entity_id = entity_id, entry_user_id = 880001L)
  texts <- c(
    damaged = "Patient''''s gait", excluded = "typed ''on purpose''",
    mixed = "it''s the patient's", fine = "Patient's gait"
  )
  ids <- vapply(texts, function(text) {
    curation_insert(
      con, "ndd_entity_review", entity_id = entity_id, synopsis = text, review_user_id = 880001L,
      review_approved = 1L, approving_user_id = 880001L, review_date = "2020-01-02 03:04:05"
    )
  }, integer(1))
  stored <- function() {
    rows <- DBI::dbGetQuery(
      con, "SELECT synopsis, review_approved, CAST(review_date AS CHAR) AS review_date
              FROM ndd_entity_review WHERE entity_id = ? ORDER BY review_id",
      params = list(entity_id)
    )
    stats::setNames(rows, names(rows))
  }

  config <- get_test_config()
  withr::local_envvar(
    MYSQL_HOST = config$host, MYSQL_PORT = config$port, MYSQL_DATABASE = config$dbname,
    MYSQL_USER = config$user, MYSQL_PASSWORD = config$password
  )
  report <- withr::local_tempfile(fileext = ".csv")
  options <- c(paste0("--only=", paste(ids, collapse = ",")), paste0("--exclude=", ids[["excluded"]]))

  before <- stored()
  output <- capture.output(plan <- main(c(options, paste0("--report=", report))))
  expect_identical(stored(), before)
  expect_match(output[length(output)], "Dry run, nothing written: ambiguous=1 excluded=1 repair=1")
  expect_true(any(grepl("Patient's gait", output, fixed = TRUE)))
  expect_equal(utils::read.csv(report)$after[[1L]], "Patient's gait")

  capture.output(applied <- main(c(options, "--apply")))
  expect_equal(applied$action, c("repaired", "excluded", "ambiguous"))
  after <- stored()
  expect_equal(after$synopsis, unname(c("Patient's gait", texts[-1L])))
  # Approval and dates are not touched, so nothing leaves or enters review.
  expect_identical(after[-1L], before[-1L])

  # A row edited after it was read is left alone.
  plan$before[[1L]] <- "an older text"
  expect_equal(apply_synopsis_repair(con, plan)$action[[1L]], "changed_meanwhile")

  # In the API container there are no MYSQL_* variables, only config.yml.
  withr::with_envvar(c(MYSQL_HOST = NA, ENVIRONMENT = "production"), {
    withr::with_dir(withr::local_tempdir(), {
      expect_error(connect_database(), "config.yml")
      yaml::write_yaml(
        list(default = list(sysndd_db = config[c("dbname", "host", "port", "user", "password")])),
        "config.yml"
      )
      from_config <- connect_database()
      expect_equal(DBI::dbGetQuery(from_config, "SELECT DATABASE() AS db")$db, config$dbname)
      DBI::dbDisconnect(from_config)
    })
  })

  # Nothing is left to do, and bad arguments never fall back to "all rows".
  capture.output(again <- main(c(options, "--apply")))
  expect_false("repaired" %in% again$action)
  for (bad in c("--only=", "--only=abc", "--aply", "--exclude=1,x")) {
    expect_error(main(bad), info = bad)
  }
})
