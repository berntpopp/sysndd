-- 064_connect_index_and_key_type_cleanup.sql
--
-- Three index and key-type repairs. No row value changes.
--
-- 1. DROP REDUNDANT INDEXES
--    Each dropped index covers exactly the leading column of another index on
--    the same table, so MySQL answers the same lookups from the other one.
--    Keeping both only makes every insert slower; `logging` gets one insert per
--    API request. An index is dropped only while its covering index exists.
--
--      comparisons_config.idx_source_name                 -> source_name (UNIQUE)
--      disease_ontology_mapping.idx_dom_disease           -> uq_disease_target
--      logging.idx_logging_timestamp                      -> idx_logging_timestamp_status
--      pubtator_annotation_cache.idx_annotation_search_id -> idx_annotation_search_type
--      pubtator_annotation_cache.idx_annotation_type      -> idx_annotation_type_norm
--
-- 2. INDEX THE CONNECT TABLES BY ENTITY
--    The entity pages, the SEO payloads and the provenance checks read a review
--    connect table by entity_id alone. entity_id was only ever the second or a
--    later column of an index, so these reads scanned the whole index.
--
-- 3. INTEGER KEYS FOR INTEGER REFERENCES
--    ndd_entity_status.category_id and ndd_review_phenotype_connect.modifier_id
--    were DOUBLE while the lookup tables they point to use INT. Joining the two
--    compares floating-point values. The conversion is skipped when a column
--    holds a fractional value, because MODIFY would round it silently.
--
-- RE-RUNNABLE: every step checks information_schema first and drops the helper
-- procedures at the start and at the end, so the file can be started again after
-- a failure at any point.

DELIMITER //

DROP PROCEDURE IF EXISTS migrate_064_drop_redundant //
DROP PROCEDURE IF EXISTS migrate_064_add_entity_index //
DROP PROCEDURE IF EXISTS migrate_064_integer_key //

CREATE PROCEDURE migrate_064_drop_redundant(
    IN p_table VARCHAR(64), IN p_redundant VARCHAR(64), IN p_covering VARCHAR(64))
BEGIN
    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = p_table AND INDEX_NAME = p_redundant
    ) AND EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = p_table AND INDEX_NAME = p_covering
    ) THEN
        SET @ddl = CONCAT('ALTER TABLE `', p_table, '` DROP INDEX `', p_redundant, '`');
        PREPARE stmt FROM @ddl;
        EXECUTE stmt;
        DEALLOCATE PREPARE stmt;
    END IF;
END //

CREATE PROCEDURE migrate_064_add_entity_index(
    IN p_table VARCHAR(64), IN p_index VARCHAR(64))
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.STATISTICS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = p_table AND INDEX_NAME = p_index
    ) THEN
        SET @ddl = CONCAT('ALTER TABLE `', p_table, '` ADD INDEX `', p_index, '` (`entity_id`)');
        PREPARE stmt FROM @ddl;
        EXECUTE stmt;
        DEALLOCATE PREPARE stmt;
    END IF;
END //

CREATE PROCEDURE migrate_064_integer_key(IN p_table VARCHAR(64), IN p_column VARCHAR(64))
BEGIN
    IF EXISTS (
        SELECT 1 FROM INFORMATION_SCHEMA.COLUMNS
        WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = p_table
          AND COLUMN_NAME = p_column AND DATA_TYPE = 'double'
    ) THEN
        SET @fractional = 0;
        SET @probe = CONCAT('SELECT COUNT(*) INTO @fractional FROM `', p_table,
                            '` WHERE `', p_column, '` <> FLOOR(`', p_column, '`)');
        PREPARE stmt FROM @probe;
        EXECUTE stmt;
        DEALLOCATE PREPARE stmt;
        IF @fractional = 0 THEN
            SET @ddl = CONCAT('ALTER TABLE `', p_table, '` MODIFY COLUMN `', p_column,
                              '` int DEFAULT 1');
            PREPARE stmt FROM @ddl;
            EXECUTE stmt;
            DEALLOCATE PREPARE stmt;
        END IF;
    END IF;
END //

CALL migrate_064_drop_redundant('comparisons_config', 'idx_source_name', 'source_name') //
CALL migrate_064_drop_redundant('disease_ontology_mapping', 'idx_dom_disease', 'uq_disease_target') //
CALL migrate_064_drop_redundant('logging', 'idx_logging_timestamp', 'idx_logging_timestamp_status') //
CALL migrate_064_drop_redundant('pubtator_annotation_cache', 'idx_annotation_search_id', 'idx_annotation_search_type') //
CALL migrate_064_drop_redundant('pubtator_annotation_cache', 'idx_annotation_type', 'idx_annotation_type_norm') //

CALL migrate_064_add_entity_index('ndd_review_phenotype_connect', 'idx_review_phenotype_entity') //
CALL migrate_064_add_entity_index('ndd_review_variation_ontology_connect', 'idx_review_variation_entity') //
CALL migrate_064_add_entity_index('ndd_review_publication_join', 'idx_review_publication_entity') //

CALL migrate_064_integer_key('ndd_entity_status', 'category_id') //
CALL migrate_064_integer_key('ndd_review_phenotype_connect', 'modifier_id') //

DROP PROCEDURE IF EXISTS migrate_064_drop_redundant //
DROP PROCEDURE IF EXISTS migrate_064_add_entity_index //
DROP PROCEDURE IF EXISTS migrate_064_integer_key //

DELIMITER ;
