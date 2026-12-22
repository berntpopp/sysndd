-- 058_re_review_batch_info.sql
--
-- One row of facts about a re-review batch as a whole: its name and whether it
-- was archived.
--
-- Until now a batch existed only as a number repeated in
-- re_review_entity_connect and re_review_assignment. Archiving just deleted the
-- assignment, so an archived batch looked like one that was never assigned:
-- "assign next batch" handed it out again and a recalculation deleted the rows
-- archiving was meant to preserve. The name typed when creating a batch was
-- never stored.
--
-- A batch without a row here has no name and is not archived. Batches archived
-- before this migration cannot be told apart from unassigned ones, so none are
-- marked; archive them again if they must stay closed.
--
-- Rerunnable: CREATE TABLE IF NOT EXISTS is the only statement.

CREATE TABLE IF NOT EXISTS `re_review_batch_info` (
  `re_review_batch` int NOT NULL,
  `batch_name` varchar(255) DEFAULT NULL,
  `created_at` timestamp NOT NULL DEFAULT CURRENT_TIMESTAMP,
  `archived_at` datetime DEFAULT NULL,
  `archived_by` int DEFAULT NULL COMMENT 'user who archived the batch',
  PRIMARY KEY (`re_review_batch`),
  KEY `idx_re_review_batch_info_archived_by` (`archived_by`),
  CONSTRAINT `fk_re_review_batch_info_archived_by`
    FOREIGN KEY (`archived_by`) REFERENCES `user` (`user_id`) ON DELETE SET NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
