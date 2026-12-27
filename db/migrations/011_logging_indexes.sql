-- Migration 011: Add indexes to logging table for efficient filtering
--
-- Adds indexes to support database-side filtering for the ViewLogs endpoint.
-- Without these indexes, MySQL performs full table scans which become slow
-- as the table grows to 1M+ rows.
--
-- Indexes created:
-- 1. idx_logging_timestamp - Single-column index for date range queries
-- 2. idx_logging_status - Single-column index for status filtering
-- 3. idx_logging_path - Prefix index (100 chars) for path prefix filtering
-- 4. idx_logging_timestamp_status - Composite index for combined filtering
-- 5. idx_logging_id_desc_status - Composite index for paginated filtered queries

-- Re-runnable: MySQL commits every DDL statement on its own, so a crash between
-- two statements leaves the file half applied and unrecorded. Each step checks
-- information_schema first, so the next start continues instead of failing.

-- IDX-01: Single-column index on timestamp for date range queries
-- Enables efficient: WHERE timestamp BETWEEN ? AND ?
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'logging' AND INDEX_NAME = 'idx_logging_timestamp'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE logging ADD INDEX idx_logging_timestamp (timestamp)');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- IDX-02: Single-column index on status for status filtering
-- Enables efficient: WHERE status = 200, WHERE status >= 400
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'logging' AND INDEX_NAME = 'idx_logging_status'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE logging ADD INDEX idx_logging_status (status)');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- IDX-03: Prefix index on path for path prefix filtering
-- Uses path(100) prefix since path is TEXT type (full-length index too large)
-- Enables efficient: WHERE path LIKE '/api/v1/%'
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'logging' AND INDEX_NAME = 'idx_logging_path'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE logging ADD INDEX idx_logging_path (path(100))');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- IDX-04: Composite index on (timestamp, status) for combined filtering
-- Column order: timestamp first (higher cardinality)
-- Enables efficient: WHERE timestamp BETWEEN ? AND ? AND status = ?
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'logging' AND INDEX_NAME = 'idx_logging_timestamp_status'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE logging ADD INDEX idx_logging_timestamp_status (timestamp, status)');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- IDX-05: Composite index on (id DESC, status) for paginated filtered queries
-- Enables efficient: SELECT ... WHERE status = ? ORDER BY id DESC LIMIT ? OFFSET ?
SET @step_done := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'logging' AND INDEX_NAME = 'idx_logging_id_desc_status'
);
SET @ddl := IF(@step_done > 0, 'SELECT 1',
  'ALTER TABLE logging ADD INDEX idx_logging_id_desc_status (id DESC, status)');
PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
