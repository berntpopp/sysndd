-- Migration 068: Create missing runtime read views
--
-- Codifies two SQL views actively queried by the API runtime that previously
-- existed only in the out-of-band db/C_Rcommands_set-table-connections.R script:
--   * search_mode_of_inheritance_list_view (search_endpoints.R, search-service.R)
--   * pubtator_human_gene_entity_view      (pubtator-gene-summary.R)
--
-- Without these in db/migrations/, pristine databases initialized solely via
-- migrations (CI, Playwright stack, fresh deployments) fail GET /api/search/inheritance/*
-- and degrade GET /api/publication/pubtator/genes.
--
-- Uses SQL SECURITY INVOKER and omits the `sysndd_db`. schema prefix (matching
-- migration 025) so any database name boots without a specific DEFINER account.
-- Keep in sync with db/C_Rcommands_set-table-connections.R.
--
-- Idempotent: CREATE OR REPLACE VIEW is safe to run multiple times.

CREATE OR REPLACE
  ALGORITHM = UNDEFINED SQL SECURITY INVOKER
  VIEW `search_mode_of_inheritance_list_view` AS
    SELECT
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term` AS `result`,
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term` AS `hpo_mode_of_inheritance_term`,
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term_name` AS `hpo_mode_of_inheritance_term_name`,
        `mode_of_inheritance_list`.`inheritance_filter` AS `inheritance_filter`,
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term_definition` AS `hpo_mode_of_inheritance_term_definition`,
        `mode_of_inheritance_list`.`sort` AS `sort`,
        'hpo_mode_of_inheritance_term' AS `search`
    FROM
        `mode_of_inheritance_list`
    WHERE
        (`mode_of_inheritance_list`.`is_active` <> 0)
    UNION SELECT
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term_name` AS `result`,
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term` AS `hpo_mode_of_inheritance_term`,
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term_name` AS `hpo_mode_of_inheritance_term_name`,
        `mode_of_inheritance_list`.`inheritance_filter` AS `inheritance_filter`,
        `mode_of_inheritance_list`.`hpo_mode_of_inheritance_term_definition` AS `hpo_mode_of_inheritance_term_definition`,
        `mode_of_inheritance_list`.`sort` AS `sort`,
        'hpo_mode_of_inheritance_term_name' AS `search`
    FROM
        `mode_of_inheritance_list`
    WHERE
        (`mode_of_inheritance_list`.`is_active` <> 0);

CREATE OR REPLACE
  ALGORITHM = UNDEFINED SQL SECURITY INVOKER
  VIEW `pubtator_human_gene_entity_view` AS
    SELECT DISTINCT
        s.pmid,
        s.doi,
        s.title,
        s.journal,
        s.date,
        s.score,
        s.text_hl,
        a.name AS gene_name,
        a.normalized_id AS gene_normalized_id,
        nal.hgnc_id,
        nal.symbol AS gene_symbol,
        e.entity_id,
        dos.disease_ontology_id_version,
        dos.disease_ontology_name,
        moi.hpo_mode_of_inheritance_term,
        moi.hpo_mode_of_inheritance_term_name,
        moi.inheritance_filter,
        e.ndd_phenotype,
        b.word_english AS ndd_phenotype_word,
        e.entry_date,
        cat.category,
        cat.category_id
    FROM `pubtator_search_cache` s
    JOIN `pubtator_annotation_cache` a
        ON s.search_id = a.search_id
    JOIN `non_alt_loci_set` nal
        ON nal.entrez_id = a.normalized_id
    LEFT JOIN `ndd_entity` e
        ON e.hgnc_id = nal.hgnc_id
    LEFT JOIN `disease_ontology_set` dos
        ON e.disease_ontology_id_version = dos.disease_ontology_id_version
    LEFT JOIN `mode_of_inheritance_list` moi
        ON e.hpo_mode_of_inheritance_term = moi.hpo_mode_of_inheritance_term
    LEFT JOIN `ndd_entity_status_approved_view` es
        ON e.entity_id = es.entity_id
    LEFT JOIN `ndd_entity_status_categories_list` cat
        ON es.category_id = cat.category_id
    LEFT JOIN `boolean_list` b
        ON e.ndd_phenotype = b.logical
    WHERE a.type = 'Gene'
      AND EXISTS (
        SELECT 1
        FROM `pubtator_annotation_cache` x
        WHERE x.search_id = s.search_id
          AND x.type = 'Species'
          AND x.normalized_id = '9606'
      )
      AND (e.is_active = 1 OR e.is_active IS NULL);
