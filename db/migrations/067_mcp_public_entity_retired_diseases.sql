-- 067_mcp_public_entity_retired_diseases.sql
--
-- MCP lists approved entities whose disease entry is inactive, as the website does.
--
-- WHY
-- ---
-- When an ontology update drops a disease that an entity uses, Force Apply keeps
-- the disease row with is_active = 0 and puts the entity into a re-review batch.
-- The entity stays approved and public: ndd_entity_view does not look at that
-- flag. The MCP views did, so MCP reported such a gene as having no entity.
--
-- WHAT CHANGED
-- ------------
-- mcp_public_entity and the SysNDD part of mcp_public_comparison no longer require
-- an active disease row. All other gates, the columns and the source tables are
-- the same as in 063 and 044, so grants stay as they are. mcp_public_disease still
-- lists active diseases only, because it is the current vocabulary.
--
-- The canonical hashes in api/functions/mcp-readonly-contract.R were updated from
-- real MySQL 8.4 output.
--
-- Idempotent: CREATE OR REPLACE VIEW.

CREATE OR REPLACE ALGORITHM = UNDEFINED DEFINER = CURRENT_USER SQL SECURITY DEFINER
VIEW `mcp_public_entity` AS
SELECT e.`entity_id`, e.`hgnc_id`, nal.`symbol`, e.`disease_ontology_id_version`,
       d.`disease_ontology_name`, e.`hpo_mode_of_inheritance_term`,
       moi.`hpo_mode_of_inheritance_term_name`, moi.`inheritance_filter`,
       e.`ndd_phenotype`, b.`word_english` AS `ndd_phenotype_word`, e.`entry_date`,
       GREATEST(e.`entry_date`, s.`status_date`,
         COALESCE(r.`review_date`, e.`entry_date`)) AS `last_update`,
       sc.`category`, sc.`category_id`
FROM `ndd_entity` e
JOIN `non_alt_loci_set` nal ON nal.`hgnc_id` = e.`hgnc_id`
JOIN `disease_ontology_set` d
  ON d.`disease_ontology_id_version` = e.`disease_ontology_id_version`
JOIN `mode_of_inheritance_list` moi
  ON moi.`hpo_mode_of_inheritance_term` = e.`hpo_mode_of_inheritance_term`
JOIN `ndd_entity_status` s
  ON s.`entity_id` = e.`entity_id` AND s.`is_active` = 1 AND s.`status_approved` = 1
JOIN `ndd_entity_status_categories_list` sc ON sc.`category_id` = s.`category_id`
JOIN `boolean_list` b ON b.`logical` = e.`ndd_phenotype`
LEFT JOIN `ndd_entity_review` r
  ON r.`entity_id` = e.`entity_id` AND r.`is_primary` = 1 AND r.`review_approved` = 1
WHERE e.`is_active` = 1
  AND nal.`status` = 'Approved'
  AND moi.`is_active` = 1
  AND sc.`is_active` = 1;

CREATE OR REPLACE ALGORITHM = UNDEFINED DEFINER = CURRENT_USER SQL SECURITY DEFINER
VIEW `mcp_public_comparison` AS
SELECT e.`hgnc_id`, e.`disease_ontology_id_version` AS `disease_ontology_id`,
       e.`hpo_mode_of_inheritance_term` AS `inheritance`, sc.`category`,
       '1' AS `pathogenicity_mode`, 'SysNDD' AS `list`, 'current' AS `version`
FROM `ndd_entity` e
JOIN `non_alt_loci_set` nal ON nal.`hgnc_id` = e.`hgnc_id`
JOIN `disease_ontology_set` d
  ON d.`disease_ontology_id_version` = e.`disease_ontology_id_version`
JOIN `mode_of_inheritance_list` moi
  ON moi.`hpo_mode_of_inheritance_term` = e.`hpo_mode_of_inheritance_term`
JOIN `ndd_entity_status` s
  ON s.`entity_id` = e.`entity_id` AND s.`is_active` = 1 AND s.`status_approved` = 1
JOIN `ndd_entity_status_categories_list` sc ON sc.`category_id` = s.`category_id`
WHERE e.`is_active` = 1 AND e.`ndd_phenotype` = 1
  AND nal.`status` = 'Approved'
  AND moi.`is_active` = 1 AND sc.`is_active` = 1
UNION ALL
SELECT c.`hgnc_id`, c.`disease_ontology_id`, c.`inheritance`, c.`category`,
       c.`pathogenicity_mode`, c.`list`, c.`version`
FROM `ndd_database_comparison` c
JOIN `non_alt_loci_set` nal
  ON c.`hgnc_id` IS NOT NULL AND nal.`hgnc_id` = c.`hgnc_id`
WHERE nal.`status` = 'Approved';
