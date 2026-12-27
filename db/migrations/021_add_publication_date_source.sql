-- 021_add_publication_date_source.sql
-- Adds provenance for publication.Publication_date so the MCP can report
-- date confidence as a stored fact instead of a heuristic.
-- Values: 'pubmed' (full structured PubDate), 'pubmed_partial' (day/month
-- defaulted), 'medline_date' (parsed from <MedlineDate>), 'unknown' (no
-- parseable date). NULL on legacy rows until the backfill script runs.

-- Re-runnable: MySQL commits every DDL statement on its own, so a crash between
-- two statements leaves the file half applied and unrecorded. Each step checks
-- information_schema first, so the next start continues instead of failing.

SET @step_done := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'publication' AND COLUMN_NAME = 'publication_date_source'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE `publication`
  ADD COLUMN `publication_date_source` VARCHAR(20) NULL DEFAULT NULL
  AFTER `Publication_date`');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
