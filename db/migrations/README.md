# Database Migrations

SQL migration files for the SysNDD MySQL schema. The API applies them
automatically at startup; this directory is the single source of truth.

## 1. What the runner does

On every API boot, `api/start_sysndd_api.R` (section 7.5, "Run database
migrations with double-checked locking") sources
`api/functions/migration-runner.R` and calls `run_migrations()` against the
shared `pool` connection. The runner:

1. Creates the `schema_version` tracking table if absent
   (`ensure_schema_version_table()`, `CREATE TABLE IF NOT EXISTS`).
2. Lists every `*.sql` file under `db/migrations/` via
   `list_migration_files()` and sorts them lexicographically (the numeric
   prefix guarantees the right order).
3. Diffs that list against `schema_version.filename WHERE success = TRUE`
   to compute pending migrations.
4. Executes each pending file in order via `execute_migration()`, splitting
   on `;` (and on `DELIMITER //` for stored-procedure files), running each
   statement with `DBI::dbExecute(immediate = TRUE)`, and inserting a
   `schema_version` row on success.

The runner is fail-fast by design: any SQL error stops execution, the
`tryCatch` at the startup call site converts it to
`stop("API startup aborted: migration failure - ...")`, and the API process
crashes. There is no "continue on error" mode, and there should not be one.
Fix the migration and redeploy.

This directory is bind-mounted **read-only** into the API container at
`/app/db/migrations`, so the runner can read but never write SQL files.

## 2. Advisory lock and fast-path

Production runs multiple API replicas behind Traefik, so startup uses
double-checked locking to coordinate them:

1. **Fast path (no lock).** `get_pending_migrations()` is called first with
   no lock held. If the pending set is empty the runner logs
   `"Fast path: schema up to date, no lock needed"` and returns. Most API
   restarts hit this path, so unchanged schemas incur one `SELECT` and zero
   lock contention.
2. **Acquire lock.** If pending migrations exist, the startup code checks
   out a dedicated connection, calls `acquire_migration_lock()` which runs
   `SELECT GET_LOCK('sysndd_migration', 30)`, and blocks for up to
   **30 seconds**. A timeout (`GET_LOCK` returned `0`) or DB error
   (returned `NULL`) is fatal — the startup `stop()`s and the container
   crash-loops until the lock becomes available.
3. **Re-check under lock.** Once the lock is held, `get_pending_migrations()`
   runs again. If another replica applied everything while we waited, the
   pending set is empty and we release the lock and continue without
   touching the schema.
4. **Apply.** Otherwise `run_migrations()` executes the pending files,
   records each in `schema_version`, and `release_migration_lock()` runs
   via `on.exit()` regardless of success or failure.

The lock is a MySQL named advisory lock (`GET_LOCK`/`RELEASE_LOCK`), not a
row or table lock. It is tied to the owning connection and MySQL releases
it automatically if the API dies mid-migration, so a crashed replica cannot
wedge the next boot.

Startup validates the migration manifest before the fast path. In non-test
startup the directory must exist, contain SQL files, have
`EXPECTED_LATEST_MIGRATION` as the actual sorted latest migration, and meet the
expected minimum file count. Missing, empty, or stale mounts are fatal and should
be fixed at packaging/deployment time.

## 3. Numbered-prefix convention

Filenames must match `<NNN>_<short_description>.sql`, e.g.

```
001_add_about_content.sql
002_add_genomic_annotations.sql
...
017_ensure_pubtator_gene_symbols.sql
```

- Three-digit zero-padded prefix so sort order matches apply order.
- Prefixes must be unique. Phase A.A4's
  `scripts/check-migration-prefixes.sh` (enforced in `make lint-api`)
  fails CI if two files share a prefix.
- Lowercase snake_case after the prefix; no spaces.
- One logical change per file. Mixing unrelated DDL makes rollback
  (see §5) painful.

The only state the runner persists is the filename, so once a migration is
recorded in `schema_version` its **contents are frozen**. Editing an
already-applied file will not re-run it and will desync envs. Write a new
migration instead. The one allowed edit is a guard that makes a file startable
again (see §4) without changing the schema it ends in.

Current high-level additions include `020_add_mcp_http_transport_artifacts.sql`
for MCP HTTP transport support, `023_add_nddscore_prediction_release.sql`
for the NDDScore prediction-layer release, gene, HPO-term, and prediction
tables plus current-release views, `025_create_core_views.sql` which
codifies the four core views (`ndd_entity_view`, `users_view`,
`search_non_alt_loci_view`, `search_disease_ontology_set`) that were
previously missing from migrations, ensuring a pristine DB boots fully, and
`026_add_entity_last_update.sql` which adds a derived `last_update` freshness
column to `ndd_entity_view` (GREATEST of entry date, approved status date, and
primary-approved review date), `029_add_rereview_refusal.sql` which adds the
re-reviewer refusal state to `re_review_entity_connect`
(`re_review_refused` flag plus `re_review_refusal_comment`,
`re_review_refused_user_id`, and `re_review_refused_date`) so a re-reviewer can
decline a complex / out-of-scope item for specialist attention (issue #54), and
`033_add_metadata_lookup_admin_columns.sql` which adds `is_active`/`sort`
lifecycle columns to the SysNDD-managed curation lookups (`modifier_list`,
`ndd_entity_status_categories_list`) so the admin `/ManageMetadata` surface can
order and soft-delete entries, and `036_add_disease_ontology_mappings.sql` which
adds the disease cross-ontology mapping foundation tables (`mondo_term`,
`mondo_xref`, `disease_ontology_mapping`, `disease_ontology_mapping_meta`) plus
five new columns on `disease_ontology_set` (`UMLS`, `MedGen`, `NCIT`, `GARD`,
`ontology_mapping_release`) as the schema contract for the cross-ontology mapping
feature (see `.superpowers/sdd/briefs/wp-a-brief.md`), and
`045_add_analysis_snapshot_release.sql` which adds the immutable, content-addressed
public analysis-snapshot release tables (`analysis_snapshot_release`,
`analysis_snapshot_release_member`, `analysis_snapshot_release_file`) that freeze
canonical-JSON copies of the active coherent public snapshots with per-file SHA-256
checksums and dependency lineage for issue #573.

`062_curation_uniqueness_guard.sql` lets MySQL enforce one active approved status
and one primary approved review per entity (functional unique keys
`uq_entity_status_active_approved` and `uq_entity_review_primary_approved`). Where
duplicates exist it keeps the row with the highest primary key, clears only the
flag of the older ones, and records them in `curation_uniqueness_repair_log`.
Writers must clear the old row before they set the new one.
`063_mcp_public_entity_direct_review_join.sql` removes the aggregate from
`mcp_public_entity`, removes the duplicate entity join from the review views, and is correct only while the review key of 062 exists.
`064_connect_index_and_key_type_cleanup.sql` drops five redundant indexes, indexes
the review connect tables by `entity_id`, and turns two `DOUBLE` keys into `INT`.
`066_mcp_public_analysis_manifest_schema_1_3.sql` moves the snapshot schema version
that `mcp_public_analysis_manifest` accepts to 1.3, together with
`ANALYSIS_SNAPSHOT_SCHEMA_VERSION`.
`067_mcp_public_entity_retired_diseases.sql` lets `mcp_public_entity` and
`mcp_public_comparison` include approved entities whose disease row is inactive, as
`ndd_entity_view` does.

## 4. Adding a new migration

1. Pick the next unused prefix: `ls db/migrations/ | sort | tail -1`, add
   one.
2. Drop a new `NNN_short_name.sql` file in this directory. **It must be
   startable again after a crash at any statement.** MySQL commits each DDL
   statement on its own and the runner records a file only after its last
   statement, so an API that stops halfway runs the same file from the top on
   the next start. Use `CREATE TABLE IF NOT EXISTS`, `INSERT ... WHERE NOT
   EXISTS`, `CREATE OR REPLACE VIEW`, and guard every `ALTER TABLE` with an
   `information_schema` check plus `PREPARE` (see `062` or `064`; MySQL has no
   `ADD COLUMN IF NOT EXISTS`). Never end a comment line with `;`: the runner
   splits there. `api/scripts/ci-check-migration-rerun.R` proves all of this in
   CI. Run it locally from `api/` with `MYSQL_HOST`, `MYSQL_PORT`, `MYSQL_USER`
   and `MYSQL_PASSWORD` of an account that may create databases.
3. Restart the API (`docker compose restart api`, or redeploy). The new
   file is picked up automatically on the next start and applied under
   the advisory lock.
4. Verify in MySQL:

   ```sql
   SELECT filename, applied_at FROM schema_version ORDER BY filename;
   ```

   The new filename should appear with a recent `applied_at`.

No manual `mysql <` redirection is needed, and none is supported — there
is no out-of-band apply path.

### Pristine database bootstrap

`000_initialize_base_schema.sql` is the mandatory bootstrap migration for an
empty database. It creates the legacy foundational tables and minimal seed
rows that the later incremental migrations assume already exist. This is what
allows production smoke and first-boot deployments to start from a brand-new
MySQL volume without importing an external dump first.

Do not bypass it by mounting ad hoc init SQL into MySQL or by hand-editing
`schema_version`. If the foundational schema needs to change, extend or amend
the `000_...` migration so pristine boot and incremental upgrades remain the
same code path.

## 5. Rollback guidance

Migrations are **forward-only**. The runner does not understand `down`
scripts and `schema_version` has no rollback column. To undo a change that
has already been applied in any environment:

1. Write a new, higher-numbered migration that reverses the DDL or data
   change (e.g. `020_drop_foo_column.sql`).
2. Commit it like any other migration.
3. Restart the API to apply it.

For an in-flight migration that crashed the API mid-file: MySQL DDL
auto-commits on each statement, so the schema may be partially applied and
the `schema_version` row **will not** have been inserted (the error short-
circuits `record_migration`). Every migration can be started again, so after a
crash (container killed, server restart, lost connection) restarting the API is
enough. If the same statement fails again, the cause is in the data or the
schema: read the error, fix that cause, and restart. Do
**not** hand-insert a `schema_version` row to "mark it applied" — that
hides the drift from the next environment.

For local dev resets, drop the dev DB container (`make docker-dev-db` +
recreate) and let the runner reapply everything from scratch.

## 6. CI smoke test

End-to-end coverage for the runner lives in Phase B4 of v11.0 (see
`.planning/_archive/legacy-plans/v11.0/phase-b.md` §B4). B4 adds a CI job that spins up a fresh
MySQL container, boots the API image against it, and asserts that
`schema_version` contains every file in `db/migrations/`. That job is the
authoritative guard that this README and the runner stay in sync — if you
change the naming convention, the startup sequencing, or the table shape,
update B4's smoke test in the same PR.

Unit coverage for the individual runner helpers
(`list_migration_files`, `split_sql_statements`, `get_pending_migrations`,
etc.) lives in `api/tests/testthat/test-unit-migration-runner.R` and runs
as part of `make test-api`.
