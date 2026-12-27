-- 033_add_metadata_lookup_admin_columns.sql
-- Adds SysNDD-managed lifecycle columns to the small controlled-vocabulary
-- lookup tables so the new Admin "Manage Metadata" view can soft-delete and
-- order rows (issue #32).
--
-- Scope (see AGENTS.md "metadata-refresh" notes): only the genuinely
-- SysNDD-managed lookups gain an `is_active` soft-delete flag and a `sort`
-- column. Ontology-derived tables (phenotype_list/HPO, disease_ontology_set,
-- non_alt_loci_set/HGNC, variation_ontology_list/VariO, mode_of_inheritance_list/HPO)
-- already carry their own lifecycle columns and are refreshed from source, so
-- they are NOT touched here.
--
-- MySQL 8.4 has no `ADD COLUMN IF NOT EXISTS` (that is MariaDB syntax), so each
-- column is added through a guarded prepared statement.
--
-- Re-runnable: MySQL commits every DDL statement on its own, so a crash between
-- two statements leaves the file half applied and unrecorded. Each step checks
-- information_schema first, so the next start continues instead of failing.

-- modifier_list: phenotype/variation modifiers (present, uncertain, ...).
-- SysNDD-managed; previously had no soft-delete or ordering column.
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'modifier_list' AND COLUMN_NAME = 'is_active'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE `modifier_list`
  ADD COLUMN `is_active` tinyint NOT NULL DEFAULT 1 AFTER `allowed_variation`');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @step_done := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'modifier_list' AND COLUMN_NAME = 'sort'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE `modifier_list`
  ADD COLUMN `sort` int DEFAULT NULL AFTER `is_active`');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- ndd_entity_status_categories_list: classification categories
-- (Definitive, Moderate, Limited, Refuted, not applicable). SysNDD-managed.
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'ndd_entity_status_categories_list' AND COLUMN_NAME = 'is_active'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE `ndd_entity_status_categories_list`
  ADD COLUMN `is_active` tinyint NOT NULL DEFAULT 1 AFTER `category`');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @step_done := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'ndd_entity_status_categories_list' AND COLUMN_NAME = 'sort'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE `ndd_entity_status_categories_list`
  ADD COLUMN `sort` int DEFAULT NULL AFTER `is_active`');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- Backfill `sort` from the existing primary keys so the admin table has a
-- stable initial ordering (NULLs sort last in the API query otherwise).
UPDATE `modifier_list` SET `sort` = `modifier_id` WHERE `sort` IS NULL;

UPDATE `ndd_entity_status_categories_list` SET `sort` = `category_id` WHERE `sort` IS NULL;
