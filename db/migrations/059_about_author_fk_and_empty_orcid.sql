-- 059_about_author_fk_and_empty_orcid.sql
--
-- 1. about_content.user_id: ON DELETE CASCADE -> ON DELETE SET NULL
--    Migration 001 tied every About page version to its author with a cascading
--    foreign key, so deleting a user account also deleted the versions that user
--    had published. If the live version was one of them, the public About page
--    silently fell back to older text or to nothing. Page history now outlives
--    the account; only the attribution is cleared.
--
-- 2. user.orcid: '' -> NULL
--    The column is UNIQUE. NULL may repeat, '' may not, so at most one account
--    could have "no ORCID". The API now writes NULL for a cleared ORCID.
--
-- Rerunnable after a partial failure: every step checks the current state, and
-- the new key is added before the old one is dropped.

DELIMITER //

DROP PROCEDURE IF EXISTS migrate_059_about_author_fk //

CREATE PROCEDURE migrate_059_about_author_fk()
BEGIN
    DECLARE old_fk VARCHAR(64) DEFAULT NULL;

    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE()
          AND TABLE_NAME = 'about_content'
          AND COLUMN_NAME = 'user_id'
          AND IS_NULLABLE = 'NO'
    ) THEN
        ALTER TABLE `about_content` MODIFY `user_id` INT NULL;
    END IF;

    -- A dump loaded with foreign key checks off can contain unknown authors,
    -- which would make the new key fail.
    UPDATE `about_content` AS a
    LEFT JOIN `user` AS u ON u.user_id = a.user_id
       SET a.user_id = NULL
     WHERE a.user_id IS NOT NULL AND u.user_id IS NULL;

    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.REFERENTIAL_CONSTRAINTS
        WHERE CONSTRAINT_SCHEMA = DATABASE()
          AND TABLE_NAME = 'about_content'
          AND CONSTRAINT_NAME = 'fk_about_content_author'
    ) THEN
        ALTER TABLE `about_content`
            ADD CONSTRAINT `fk_about_content_author`
            FOREIGN KEY (`user_id`) REFERENCES `user` (`user_id`) ON DELETE SET NULL;
    END IF;

    -- The original key has a generated name, so look it up.
    SELECT CONSTRAINT_NAME INTO old_fk
      FROM INFORMATION_SCHEMA.REFERENTIAL_CONSTRAINTS
     WHERE CONSTRAINT_SCHEMA = DATABASE()
       AND TABLE_NAME = 'about_content'
       AND REFERENCED_TABLE_NAME = 'user'
       AND CONSTRAINT_NAME <> 'fk_about_content_author'
     LIMIT 1;

    IF old_fk IS NOT NULL THEN
        SET @ddl_059 = CONCAT('ALTER TABLE `about_content` DROP FOREIGN KEY `', old_fk, '`');
        PREPARE stmt_059 FROM @ddl_059;
        EXECUTE stmt_059;
        DEALLOCATE PREPARE stmt_059;
        SET @ddl_059 = NULL;
    END IF;
END //

CALL migrate_059_about_author_fk() //

DROP PROCEDURE IF EXISTS migrate_059_about_author_fk //

DELIMITER ;

UPDATE `user` SET `orcid` = NULL WHERE TRIM(`orcid`) = '';
