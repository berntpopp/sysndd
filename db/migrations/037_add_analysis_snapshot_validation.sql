-- db/migrations/037_add_analysis_snapshot_validation.sql
-- Partition-level cluster-validation metrics + human-facing DB release label on snapshots.
-- Re-runnable: MySQL commits every DDL statement on its own, so a crash between
-- two statements leaves the file half applied and unrecorded. Each step checks
-- information_schema first, so the next start continues instead of failing.
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'analysis_snapshot_manifest' AND COLUMN_NAME = 'validation_json'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE analysis_snapshot_manifest
  ADD COLUMN validation_json    JSON         DEFAULT NULL,
  ADD COLUMN db_release_version VARCHAR(64)  DEFAULT NULL,
  ADD COLUMN db_release_commit  VARCHAR(64)  DEFAULT NULL');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
