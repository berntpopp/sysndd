-- 063_mcp_public_entity_direct_review_join.sql
--
-- Read one entity from mcp_public_entity without computing all of them.
--
-- WHY
-- ---
-- Migration 044 derived last_update with MAX(review_date) ... GROUP BY. A view
-- with an aggregate cannot be merged into the query that reads it, so MySQL
-- built the complete entity list for every single-entity lookup, and again for
-- each mcp_public_review_* view, which join mcp_public_entity. One MCP batch
-- request for 20 entities took seconds and blocked the single-threaded sidecar.
--
-- WHAT CHANGED
-- ------------
-- The aggregate is gone. The view joins the entity's primary approved review
-- directly, so MySQL merges the view and uses the entity_id indexes. Columns,
-- gates and values are the same.
--
-- DEPENDS ON 062
-- --------------
-- Without MAX, a second primary approved review would list the entity twice.
-- Migration 062 makes that impossible with a unique key. Do not drop that key
-- without restoring the aggregate here.
--
-- The definition is attested: mcp_readonly_canonical_view_hashes() in
-- api/functions/mcp-readonly-contract.R pins the MySQL 8.4 rendering of this
-- view. The migration owner stays the definer and grants are kept, so the MCP
-- account does not have to be provisioned again.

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
  AND d.`is_active` = 1
  AND moi.`is_active` = 1
  AND sc.`is_active` = 1;
