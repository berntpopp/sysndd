# test-integration-ontology-set-refresh.R
#
# An ontology update replaces disease_ontology_set while entities reference its
# version ids. These tests run the real builder, safeguard and table refresh
# against MySQL and check what each entity's disease means afterwards.
#
# refresh_disease_ontology_set() opens its own transaction, so the tests cannot
# use with_test_db_transaction(). They own a connection and put the table back.

library(testthat)

source_api_file("functions/omim-functions.R", local = FALSE, envir = globalenv())
source_api_file("functions/ontology-functions.R", local = FALSE, envir = globalenv())
source_api_file("functions/metadata-refresh.R", local = FALSE, envir = globalenv())
source_api_file("functions/ontology-entity-conflicts.R", local = FALSE, envir = globalenv())

GENES <- tibble::tibble(symbol = c("GA", "GB", "GC"), hgnc_id = c("HGNC:99001", "HGNC:99005", "HGNC:99006"))
MODES <- tibble::tibble(
  hpo_mode_of_inheritance_term_name = c("Autosomal dominant inheritance", "Autosomal recessive inheritance"),
  hpo_mode_of_inheritance_term = c("HP:0000006", "HP:0000007")
)

# genemap2 rows -> disease_ontology_set rows, as the update job builds them.
build <- function(..., existing = NULL) {
  build_omim_from_genemap2(tibble::tribble(...), GENES, MODES, existing) |>
    dplyr::mutate(is_active = TRUE)
}

ontology_db <- function(env = parent.frame()) {
  skip_if_no_test_db()
  conn <- get_test_db_connection()
  withr::defer(DBI::dbDisconnect(conn), envir = env)
  if (!DBI::dbExistsTable(conn, "ndd_entity")) skip("schema not loaded")
  saved <- DBI::dbGetQuery(conn, "SELECT * FROM disease_ontology_set")
  modes_before <- DBI::dbGetQuery(
    conn, "SELECT hpo_mode_of_inheritance_term t FROM mode_of_inheritance_list"
  )$t
  withr::defer({
    DBI::dbExecute(conn, "DELETE FROM ndd_entity WHERE hgnc_id LIKE 'HGNC:9900_'")
    DBI::dbExecute(conn, "DELETE FROM disease_ontology_set WHERE disease_ontology_id LIKE 'OMIM:9900__'")
    left <- DBI::dbGetQuery(conn, "SELECT disease_ontology_id_version v FROM disease_ontology_set")$v
    lost <- saved[!saved$disease_ontology_id_version %in% left, , drop = FALSE]
    if (nrow(lost) > 0) DBI::dbAppendTable(conn, "disease_ontology_set", lost)
    DBI::dbExecute(conn, "DELETE FROM non_alt_loci_set WHERE hgnc_id LIKE 'HGNC:9900_'")
    DBI::dbExecute(conn, "DELETE FROM user WHERE user_id = 990001")
    for (term in setdiff(MODES$hpo_mode_of_inheritance_term, modes_before)) {
      DBI::dbExecute(
        conn, "DELETE FROM mode_of_inheritance_list WHERE hpo_mode_of_inheritance_term = ?",
        params = list(term)
      )
    }
  }, envir = env)
  DBI::dbExecute(conn, "INSERT INTO user (user_id, user_name) VALUES (990001, 'ontology_refresh_test')")
  DBI::dbAppendTable(conn, "non_alt_loci_set", GENES)
  for (term in setdiff(MODES$hpo_mode_of_inheritance_term, modes_before)) {
    DBI::dbExecute(
      conn, "INSERT INTO mode_of_inheritance_list (hpo_mode_of_inheritance_term) VALUES (?)",
      params = list(term)
    )
  }
  conn
}

add_entity <- function(conn, gene, mode, version, active = 1) {
  DBI::dbExecute(
    conn,
    paste(
      "INSERT INTO ndd_entity (hgnc_id, hpo_mode_of_inheritance_term, disease_ontology_id_version,",
      "ndd_phenotype, entry_user_id, is_active) VALUES (?, ?, ?, 1, 990001, ?)"
    ),
    params = list(gene, mode, version, active)
  )
}

# What each test entity's disease row says; NA when the reference dangles.
entity_meaning <- function(conn) {
  DBI::dbGetQuery(
    conn,
    paste(
      "SELECT e.hgnc_id AS entity_gene, e.disease_ontology_id_version AS version,",
      "d.hgnc_id AS disease_gene, d.hpo_mode_of_inheritance_term AS mode, d.is_active",
      "FROM ndd_entity e LEFT JOIN disease_ontology_set d",
      "ON d.disease_ontology_id_version = e.disease_ontology_id_version",
      "WHERE e.hgnc_id LIKE 'HGNC:9900_' ORDER BY e.hgnc_id, e.entity_id"
    )
  )
}

current_set <- function(conn) DBI::dbGetQuery(conn, "SELECT * FROM disease_ontology_set")

entity_refs <- function(conn) {
  DBI::dbGetQuery(
    conn,
    "SELECT disease_ontology_id_version, hgnc_id, hpo_mode_of_inheritance_term, ndd_phenotype FROM ndd_entity"
  )
}

test_that("a gene that sorts first does not take over an id that entities use", {
  conn <- ontology_db()
  before <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GB", "D", "OMIM:990001", "Autosomal dominant",
    "GC", "D", "OMIM:990001", "Autosomal dominant"
  )
  expect_equal(before$disease_ontology_id_version, c("OMIM:990001_1", "OMIM:990001_2"))
  refresh_disease_ontology_set(conn, before)
  add_entity(conn, "HGNC:99005", "HP:0000006", "OMIM:990001_1")
  add_entity(conn, "HGNC:99006", "HP:0000006", "OMIM:990001_2")

  update <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "D", "OMIM:990001", "Autosomal dominant",
    "GB", "D", "OMIM:990001", "Autosomal dominant",
    "GC", "D", "OMIM:990001", "Autosomal dominant",
    existing = current_set(conn)
  )
  expect_equal(update$disease_ontology_id_version, c("OMIM:990001_3", "OMIM:990001_1", "OMIM:990001_2"))
  additive <- extract_additive_ontology_terms(update, current_set(conn))
  expect_equal(additive$hgnc_id, "HGNC:99001")

  safeguard <- identify_critical_ontology_changes(update, current_set(conn), entity_refs(conn))
  expect_equal(safeguard$summary$total_affected, 0)
  refresh_disease_ontology_set(conn, update, safeguard$auto_fixes)
  meaning <- entity_meaning(conn)
  expect_equal(meaning$disease_gene, meaning$entity_gene)
  expect_equal(meaning$version, c("OMIM:990001_1", "OMIM:990001_2"))
})

test_that("a set numbered by position is detected and entities move to the right rows", {
  conn <- ontology_db()
  row <- function(suffix, gene, name = "D") {
    tibble::tibble(
      disease_ontology_id_version = paste0("OMIM:990001_", suffix), disease_ontology_id = "OMIM:990001",
      disease_ontology_name = name, disease_ontology_source = "mim2gene",
      hgnc_id = gene, hpo_mode_of_inheritance_term = "HP:0000006", is_active = TRUE
    )
  }
  refresh_disease_ontology_set(conn, row(1:2, c("HGNC:99005", "HGNC:99006")))
  add_entity(conn, "HGNC:99005", "HP:0000006", "OMIM:990001_1")
  add_entity(conn, "HGNC:99006", "HP:0000006", "OMIM:990001_2")
  renumbered <- row(1:3, c("HGNC:99001", "HGNC:99005", "HGNC:99006"))

  # Without the remapping the refresh refuses and changes nothing.
  expect_error(refresh_disease_ontology_set(conn, renumbered), "stand for another gene")
  expect_equal(nrow(current_set(conn)[current_set(conn)$disease_ontology_id == "OMIM:990001", ]), 2)

  safeguard <- identify_critical_ontology_changes(renumbered, current_set(conn), entity_refs(conn))
  expect_equal(safeguard$auto_fixes$old_version, c("OMIM:990001_1", "OMIM:990001_2"))
  expect_equal(safeguard$auto_fixes$new_version, c("OMIM:990001_2", "OMIM:990001_3"))
  expect_equal(safeguard$summary$truly_critical, 0)

  # 1 -> 2 and 2 -> 3 at once: one after the other would merge both entities.
  refresh_disease_ontology_set(conn, renumbered, safeguard$auto_fixes)
  meaning <- entity_meaning(conn)
  expect_equal(meaning$version, c("OMIM:990001_2", "OMIM:990001_3"))
  expect_equal(meaning$disease_gene, meaning$entity_gene)
})

test_that("rows that only hidden entities use are kept as inactive rows", {
  conn <- ontology_db()
  before <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "Gone, hidden entity", "OMIM:990002", "Autosomal dominant",
    "GB", "Gone, unused", "OMIM:990003", "Autosomal dominant",
    "GC", "Stays", "OMIM:990004", "Autosomal dominant"
  )
  refresh_disease_ontology_set(conn, before)
  add_entity(conn, "HGNC:99001", "HP:0000006", "OMIM:990002", active = 0)
  update <- before[3, ]

  visible <- DBI::dbGetQuery(conn, "SELECT disease_ontology_id_version FROM ndd_entity_view")
  safeguard <- identify_critical_ontology_changes(
    update, current_set(conn), entity_refs(conn), visible$disease_ontology_id_version
  )
  expect_equal(safeguard$summary$truly_critical, 0)
  expect_equal(safeguard$retained$disease_ontology_id_version, "OMIM:990002")

  result <- refresh_disease_ontology_set(conn, update, safeguard$auto_fixes)
  expect_equal(result$compatibility_rows, 1)
  expect_equal(entity_meaning(conn)[c("disease_gene", "is_active")],
               data.frame(disease_gene = "HGNC:99001", is_active = 0L))
  versions <- current_set(conn)$disease_ontology_id_version
  expect_true(all(c("OMIM:990002", "OMIM:990004") %in% versions))
  expect_false("OMIM:990003" %in% versions)

  # The kept row comes back to life when OMIM lists it again.
  back <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "Gone, hidden entity", "OMIM:990002", "Autosomal dominant",
    existing = current_set(conn)
  )
  refresh_disease_ontology_set(conn, dplyr::bind_rows(update, back))
  expect_equal(entity_meaning(conn)$is_active, 1L)
})

test_that("a renamed disease with several rows can be written", {
  conn <- ontology_db()
  before <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "Old name A", "OMIM:990005", "Autosomal dominant",
    "GB", "Old name B", "OMIM:990005", "Autosomal dominant"
  )
  refresh_disease_ontology_set(conn, before)
  add_entity(conn, "HGNC:99001", "HP:0000006", "OMIM:990005_1")
  update <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "New name A", "OMIM:990005", "Autosomal dominant",
    "GB", "Old name B", "OMIM:990005", "Autosomal dominant",
    existing = current_set(conn)
  )
  safeguard <- identify_critical_ontology_changes(update, current_set(conn), entity_refs(conn))
  expect_equal(safeguard$summary$total_affected, 1)
  expect_equal(safeguard$summary$truly_critical, 0)
  refresh_disease_ontology_set(conn, update, safeguard$auto_fixes)
  expect_equal(entity_meaning(conn)$version, "OMIM:990005_1")
  names <- current_set(conn)
  expect_equal(names$disease_ontology_name[names$disease_ontology_id_version == "OMIM:990005_1"], "New name A")
})

test_that("a remapping to an id that does not exist is refused", {
  conn <- ontology_db()
  before <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "D", "OMIM:990006", "Autosomal dominant"
  )
  refresh_disease_ontology_set(conn, before)
  add_entity(conn, "HGNC:99001", "HP:0000006", "OMIM:990006")
  expect_error(
    refresh_disease_ontology_set(
      conn, before, tibble::tibble(old_version = "OMIM:990006", new_version = "OMIM:990099")
    ),
    "would lose their disease"
  )
  expect_equal(entity_meaning(conn)$disease_gene, "HGNC:99001")
})

# The two durable handlers, with the download replaced and the real database.
run_ontology_handlers <- function(update, env = parent.frame()) {
  for (file in c(
    "import-guards", "async-job-force-apply-payload", "async-job-omim-apply", "async-job-provider-handlers"
  )) {
    source_api_file(paste0("functions/", file, ".R"), local = FALSE, envir = globalenv())
  }
  mocks <- list(
    async_job_db_connect = get_test_db_connection,
    .async_job_progress_reporter = function(...) function(...) invisible(NULL),
    .async_job_chain_ontology_mapping_refresh = function() invisible(NULL),
    process_combine_ontology = function(..., existing_versions) update(existing_versions)
  )
  for (name in names(mocks)) assign(name, mocks[[name]], envir = globalenv())
  withr::defer({
    rm(list = names(mocks), envir = globalenv())
    source_api_file("functions/ontology-functions.R", local = FALSE, envir = globalenv())
  }, envir = env)
}

test_that("the update job blocks on visible entities and Force Apply keeps their rows", {
  conn <- ontology_db()
  withr::local_envvar(IMPORT_MIN_ROWS_DISEASE_ONTOLOGY_SET = "1")
  before <- build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "Gone, visible", "OMIM:990007", "Autosomal dominant",
    "GB", "Gone, hidden", "OMIM:990008", "Autosomal dominant",
    "GC", "Stays", "OMIM:990009", "Autosomal dominant"
  )
  refresh_disease_ontology_set(conn, before)
  add_entity(conn, "HGNC:99001", "HP:0000006", "OMIM:990007")
  add_entity(conn, "HGNC:99005", "HP:0000006", "OMIM:990008", active = 0)
  entity <- DBI::dbGetQuery(conn, "SELECT entity_id FROM ndd_entity WHERE hgnc_id = 'HGNC:99001'")$entity_id
  # ndd_entity_view shows entities with a primary, approved review and status only.
  view_query <- DBI::dbGetQuery
  local_mocked_bindings(
    dbGetQuery = function(conn, statement, ...) {
      if (grepl("ndd_entity_view", statement, fixed = TRUE)) {
        return(data.frame(entity_id = entity, disease_ontology_id_version = "OMIM:990007"))
      }
      view_query(conn, statement, ...)
    },
    .package = "DBI"
  )

  seen <- NULL
  run_ontology_handlers(function(existing) {
    seen <<- existing
    before[3, ]
  })
  withr::local_dir(withr::local_tempdir())
  job <- data.frame(job_id = "job")
  blocked <- .async_job_run_omim_update(job, list(), NULL, NULL)
  # The numbering starts from what the database holds, not from the payload.
  expect_true("OMIM:990007" %in% seen$disease_ontology_id_version)
  expect_equal(blocked$status, "blocked")
  expect_equal(blocked$critical_count, 1)
  expect_equal(blocked$critical_entities[[1]]$disease_ontology_id_version, "OMIM:990007")

  created <- NULL
  assign("batch_create", function(criteria, ...) {
    created <<- criteria$entity_ids
    list(status = 200, entry = list(batch_id = 7))
  }, envir = globalenv())
  withr::defer(rm("batch_create", envir = globalenv()))
  applied <- .async_job_run_force_apply_ontology(
    job,
    list(
      csv_path = blocked$pending_csv_path, auto_fixes_raw = blocked$auto_fixes,
      critical_entities_raw = blocked$critical_entities, requesting_user_id = 990001
    ),
    NULL, NULL
  )
  expect_equal(applied$status, "success")
  expect_equal(applied$compatibility_rows, 2)
  expect_equal(created, entity)
  expect_equal(entity_meaning(conn)$disease_gene, c("HGNC:99001", "HGNC:99005"))
  expect_equal(entity_meaning(conn)$is_active, c(0L, 0L))

  # The next update finds the accepted row again. It stays on the list for the
  # curators but does not block every future update.
  again <- .async_job_run_omim_update(job, list(), NULL, NULL)
  expect_equal(again$status, "success")
  expect_equal(again$accepted_open_count, 1)
  expect_equal(again$accepted_open_entities[[1]]$disease_ontology_id_version, "OMIM:990007")
  expect_equal(entity_meaning(conn)$disease_gene, c("HGNC:99001", "HGNC:99005"))
})

test_that("two entities whose diseases become one block the update instead of breaking it", {
  conn <- ontology_db()
  row <- function(version, name) {
    tibble::tibble(
      disease_ontology_id_version = version, disease_ontology_id = "OMIM:990010",
      disease_ontology_name = name, disease_ontology_source = "mim2gene",
      hgnc_id = "HGNC:99001", hpo_mode_of_inheritance_term = "HP:0000006", is_active = TRUE
    )
  }
  refresh_disease_ontology_set(conn, row(c("OMIM:990010_1", "OMIM:990010_2"), c("Name 1", "Name 2")))
  add_entity(conn, "HGNC:99001", "HP:0000006", "OMIM:990010_1")
  add_entity(conn, "HGNC:99001", "HP:0000006", "OMIM:990010_2")
  merged <- row("OMIM:990010_3", "Name 3")

  safeguard <- identify_critical_ontology_changes(merged, current_set(conn), entity_refs(conn))
  expect_equal(nrow(safeguard$auto_fixes), 0)
  expect_equal(safeguard$critical$disease_ontology_id_version, c("OMIM:990010_1", "OMIM:990010_2"))
  expect_equal(safeguard$critical$reason, rep("duplicate_entity", 2))
  refresh_disease_ontology_set(conn, merged, safeguard$auto_fixes)
  expect_equal(entity_meaning(conn)$version, c("OMIM:990010_1", "OMIM:990010_2"))

  # Only one of the two moves: the other version is still listed.
  partly <- row(c("OMIM:990010_2", "OMIM:990010_3"), c("Name 2", "Name 3"))
  refresh_disease_ontology_set(conn, row(c("OMIM:990010_1", "OMIM:990010_2"), c("Name 1", "Name 2")))
  fixes <- tibble::tibble(old_version = "OMIM:990010_1", new_version = "OMIM:990010_3")
  expect_equal(ontology_colliding_fixes(fixes, entity_refs(conn)), character())
  fixes$new_version <- "OMIM:990010_2"
  expect_equal(ontology_colliding_fixes(fixes, entity_refs(conn)), "OMIM:990010_1")
  refresh_disease_ontology_set(conn, partly, tibble::tibble(
    old_version = "OMIM:990010_1", new_version = "OMIM:990010_3"
  ))
  expect_equal(entity_meaning(conn)$version, c("OMIM:990010_3", "OMIM:990010_2"))
})

# The state that numbering by position left behind: OMIM:990011_1 was gene GB,
# then GA was listed before it.
shifted_references <- function(conn) {
  refresh_disease_ontology_set(conn, build(
    ~Approved_Symbol, ~disease_ontology_name, ~disease_ontology_id, ~hpo_mode_of_inheritance_term_name,
    "GA", "D", "OMIM:990011", "Autosomal dominant",
    "GB", "D", "OMIM:990011", "Autosomal dominant",
    "GC", "D", "OMIM:990011", "Autosomal dominant",
    "GC", "D", "OMIM:990012", "Autosomal recessive"
  ))
  add_entity(conn, "HGNC:99005", "HP:0000006", "OMIM:990011_1") # shifted, belongs on _2
  add_entity(conn, "HGNC:99006", "HP:0000006", "OMIM:990011_3") # correct
  add_entity(conn, "HGNC:99006", "HP:0000006", "OMIM:990012") # other inheritance, no such row
  add_entity(conn, "HGNC:99006", "HP:0000006", "OMIM:990011_2") # belongs on _3, which is taken
  add_entity(conn, "HGNC:99001", "HP:0000007", "OMIM:990011_2", active = 0) # deleted entity
}

test_that("references that shifted earlier are reported with the version they mean", {
  conn <- ontology_db()
  shifted_references(conn)
  before <- entity_refs(conn)
  report <- ontology_entity_conflicts(conn)
  report <- report[grepl("HGNC:9900", report$hgnc_id), ]
  expect_equal(report$disease_ontology_id_version, c("OMIM:990011_1", "OMIM:990012", "OMIM:990011_2"))
  expect_equal(report$conflict, c("gene", "inheritance", "gene"))
  expect_equal(report$disease_symbol, c("GA", "GC", "GB"))
  expect_equal(report$suggested_version, c("OMIM:990011_2", NA, NA))
  expect_equal(report$suggestion, c("found", "none", "duplicate"))
  expect_equal(entity_refs(conn), before)
})

test_that("the update job reports the conflicts and leaves the entities alone", {
  conn <- ontology_db()
  withr::local_envvar(IMPORT_MIN_ROWS_DISEASE_ONTOLOGY_SET = "1")
  shifted_references(conn)
  before <- entity_refs(conn)
  run_ontology_handlers(function(existing) dplyr::filter(existing, grepl("OMIM:9900", disease_ontology_id)))
  withr::local_dir(withr::local_tempdir())
  result <- .async_job_run_omim_update(data.frame(job_id = "job"), list(), NULL, NULL)
  expect_equal(result$status, "success")
  expect_equal(result$conflicting_entity_count, 3)
  expect_equal(result$conflicting_entities[[1]]$suggested_version, "OMIM:990011_2")
  expect_equal(entity_refs(conn), before)

  # A failing report must not turn a finished update into a failed job.
  report <- ontology_entity_conflicts
  withr::defer(assign("ontology_entity_conflicts", report, envir = globalenv()))
  assign("ontology_entity_conflicts", function(conn) stop("gone away"), envir = globalenv())
  result <- .async_job_run_omim_update(data.frame(job_id = "job"), list(), NULL, NULL)
  expect_equal(result$status, "success")
  expect_true(is.na(result$conflicting_entity_count))
})

test_that("the operator script moves entities only with --apply", {
  conn <- ontology_db()
  shifted_references(conn)
  before <- entity_refs(conn)
  script <- new.env(parent = globalenv())
  withr::with_dir(
    get_api_dir(), sys.source(file.path("scripts", "repair-entity-disease-versions.R"), envir = script)
  )
  script$connect_database <- get_test_db_connection
  run <- function(...) {
    report <- NULL
    capture.output(report <- script$main(c(...)))
    report[grepl("HGNC:9900", report$hgnc_id), ]
  }
  expect_equal(run()$action, c("would_move", "kept", "kept"))
  expect_equal(entity_refs(conn), before)
  expect_error(run("--aply"), "Unknown argument")
  expect_error(run("--only=", "--apply"), "Unknown argument")

  id <- run()$entity_id[[1]]
  expect_equal(run("--apply", paste0("--exclude=", id))$action, c("kept", "kept"))
  expect_equal(entity_refs(conn), before)
  expect_equal(run("--apply", paste0("--only=", id))$action, "moved")
  expect_equal(entity_meaning(conn)$version[entity_meaning(conn)$entity_gene == "HGNC:99005"], "OMIM:990011_2")
  expect_equal(run()$action, c("kept", "kept"))
})
