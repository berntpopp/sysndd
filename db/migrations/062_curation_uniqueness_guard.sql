-- 062_curation_uniqueness_guard.sql
--
-- Let the database enforce the two curation invariants every public read
-- depends on:
--   * an entity has at most one ACTIVE, APPROVED status
--     (ndd_entity_status.is_active = 1 AND status_approved = 1), and
--   * an entity has at most one PRIMARY, APPROVED review
--     (ndd_entity_review.is_primary = 1 AND review_approved = 1).
--
-- Until now only application code kept them. When it did not, the entity
-- appeared twice in ndd_entity_view with contradicting classifications, and
-- every count or join on entity_id was inflated.
--
-- HOW IT WORKS
-- ------------
-- Each table gets a generated column that holds entity_id while the row is in
-- the served state and NULL otherwise, plus a UNIQUE key on that column. MySQL
-- allows any number of NULLs in a unique key, so drafts, history and pending
-- rows are unrestricted. A pending review may also still be flagged
-- is_primary = 1; only the approved one counts.
-- The columns are INVISIBLE: SELECT * and dplyr::tbl() do not see them, so no
-- API response or insert changes shape.
--
-- Writers must clear the old row before they set the new one. status_approve()
-- and review_approve() already work in that order.
--
-- EXISTING DUPLICATES
-- -------------------
-- The unique key cannot be added while duplicates exist. For each affected
-- entity the newest row (highest primary key) stays live. The older ones lose
-- only the is_active / is_primary flag: that is the state an ordinary approval
-- leaves behind, and no row is deleted. Every cleared row is recorded in
-- curation_uniqueness_repair_log. Review that table after the deploy:
--
--   SELECT * FROM curation_uniqueness_repair_log ORDER BY entity_id;
--
-- If the older row was the right one, approve it again in the curation UI.
--
-- RE-RUNNABLE: MySQL commits DDL statement by statement, so this file may be
-- started again from any point. The repair (log + clear) is one transaction,
-- and each ALTER runs only when its column or key is still missing.

CREATE TABLE IF NOT EXISTS `curation_uniqueness_repair_log` (
  `repair_id` int NOT NULL AUTO_INCREMENT,
  `table_name` varchar(64) NOT NULL,
  `row_id` int NOT NULL COMMENT 'status_id or review_id whose flag was cleared',
  `entity_id` int NOT NULL,
  `kept_row_id` int NOT NULL COMMENT 'row of the same entity that stays live',
  `cleared_flag` varchar(64) NOT NULL,
  `repaired_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (`repair_id`),
  UNIQUE KEY `uq_curation_uniqueness_repair_row` (`table_name`, `row_id`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

START TRANSACTION;

INSERT IGNORE INTO `curation_uniqueness_repair_log`
  (`table_name`, `row_id`, `entity_id`, `kept_row_id`, `cleared_flag`)
SELECT 'ndd_entity_status', s.`status_id`, s.`entity_id`, k.`kept_id`, 'is_active'
FROM `ndd_entity_status` s
JOIN (
  SELECT `entity_id`, MAX(`status_id`) AS `kept_id`
  FROM `ndd_entity_status`
  WHERE `is_active` = 1 AND `status_approved` = 1 AND `entity_id` IS NOT NULL
  GROUP BY `entity_id`
  HAVING COUNT(*) > 1
) k ON k.`entity_id` = s.`entity_id`
WHERE s.`is_active` = 1 AND s.`status_approved` = 1 AND s.`status_id` <> k.`kept_id`;

UPDATE `ndd_entity_status` s
JOIN (
  SELECT `entity_id`, MAX(`status_id`) AS `kept_id`
  FROM `ndd_entity_status`
  WHERE `is_active` = 1 AND `status_approved` = 1 AND `entity_id` IS NOT NULL
  GROUP BY `entity_id`
  HAVING COUNT(*) > 1
) k ON k.`entity_id` = s.`entity_id`
SET s.`is_active` = 0
WHERE s.`is_active` = 1 AND s.`status_approved` = 1 AND s.`status_id` <> k.`kept_id`;

INSERT IGNORE INTO `curation_uniqueness_repair_log`
  (`table_name`, `row_id`, `entity_id`, `kept_row_id`, `cleared_flag`)
SELECT 'ndd_entity_review', r.`review_id`, r.`entity_id`, k.`kept_id`, 'is_primary'
FROM `ndd_entity_review` r
JOIN (
  SELECT `entity_id`, MAX(`review_id`) AS `kept_id`
  FROM `ndd_entity_review`
  WHERE `is_primary` = 1 AND `review_approved` = 1 AND `entity_id` IS NOT NULL
  GROUP BY `entity_id`
  HAVING COUNT(*) > 1
) k ON k.`entity_id` = r.`entity_id`
WHERE r.`is_primary` = 1 AND r.`review_approved` = 1 AND r.`review_id` <> k.`kept_id`;

UPDATE `ndd_entity_review` r
JOIN (
  SELECT `entity_id`, MAX(`review_id`) AS `kept_id`
  FROM `ndd_entity_review`
  WHERE `is_primary` = 1 AND `review_approved` = 1 AND `entity_id` IS NOT NULL
  GROUP BY `entity_id`
  HAVING COUNT(*) > 1
) k ON k.`entity_id` = r.`entity_id`
SET r.`is_primary` = 0
WHERE r.`is_primary` = 1 AND r.`review_approved` = 1 AND r.`review_id` <> k.`kept_id`;

COMMIT;

SET @has_status_slot := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'ndd_entity_status'
    AND COLUMN_NAME = 'active_approved_entity_id'
);

SET @ddl := IF(@has_status_slot = 0,
  'ALTER TABLE `ndd_entity_status`
     ADD COLUMN `active_approved_entity_id` int
       GENERATED ALWAYS AS
         (CASE WHEN `is_active` = 1 AND `status_approved` = 1 THEN `entity_id` ELSE NULL END)
       STORED INVISIBLE',
  'SELECT 1');

PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

-- `> 0`, not `= 1`: STATISTICS has one row per indexed column.
SET @has_status_key := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'ndd_entity_status'
    AND INDEX_NAME = 'uq_entity_status_active_approved'
);

SET @ddl := IF(@has_status_key > 0,
  'SELECT 1',
  'ALTER TABLE `ndd_entity_status`
     ADD UNIQUE KEY `uq_entity_status_active_approved` (`active_approved_entity_id`)');

PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @has_review_slot := (
  SELECT COUNT(*) FROM information_schema.COLUMNS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'ndd_entity_review'
    AND COLUMN_NAME = 'primary_approved_entity_id'
);

SET @ddl := IF(@has_review_slot = 0,
  'ALTER TABLE `ndd_entity_review`
     ADD COLUMN `primary_approved_entity_id` int
       GENERATED ALWAYS AS
         (CASE WHEN `is_primary` = 1 AND `review_approved` = 1 THEN `entity_id` ELSE NULL END)
       STORED INVISIBLE',
  'SELECT 1');

PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;

SET @has_review_key := (
  SELECT COUNT(*) FROM information_schema.STATISTICS
  WHERE TABLE_SCHEMA = DATABASE()
    AND TABLE_NAME = 'ndd_entity_review'
    AND INDEX_NAME = 'uq_entity_review_primary_approved'
);

SET @ddl := IF(@has_review_key > 0,
  'SELECT 1',
  'ALTER TABLE `ndd_entity_review`
     ADD UNIQUE KEY `uq_entity_review_primary_approved` (`primary_approved_entity_id`)');

PREPARE stmt FROM @ddl;
EXECUTE stmt;
DEALLOCATE PREPARE stmt;
