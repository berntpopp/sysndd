-- 060_analysis_source_version_row_identity.sql
--
-- Make `mcp_public_analysis_source_version` describe WHICH rows are public, not
-- just how many there are and how recent the newest one is.
--
-- WHY THIS MIGRATION EXISTS
-- -------------------------
-- The version decides whether a public analysis snapshot is still current. The
-- definition from 044 hashed row counts plus MAX(status_date) / MAX(review_date).
-- Approving a row does not touch those dates, so approvals that arrive out of
-- order were invisible: status A submitted Monday, status B submitted and
-- approved Tuesday, status A approved Wednesday. The count (one active approved
-- status per entity) and the newest date both stay the same, the category of the
-- entity changes, and every snapshot keeps reading as "available" with the old
-- category until it ages out.
--
-- HOW THE DIGEST WORKS
-- --------------------
-- Each source contributes "<row count>:<digest>", where the digest is the XOR of
-- one SHA-256 per row over the columns the analyses read.
--   * XOR does not depend on row order, so no ORDER BY is needed and the value is
--     the same whichever index the optimizer picks.
--   * It is a fixed 32 bytes. GROUP_CONCAT would be cut silently at
--     group_concat_max_len and hide every change behind the cut.
--   * Every row hash starts with the primary key, so rows cannot cancel out in
--     the tables; the count covers a view row that appears twice.
--   * CRC32 is deliberately not used: XOR-ed CRCs of equal-length strings cancel
--     when two rows swap a value (A: 1 -> 2 while B: 2 -> 1).
-- The review and status dates go in as UNIX_TIMESTAMP, so the version is the same
-- for API and MCP sessions that run in different time zones. `phenotype_date` is
-- left out on purpose: no analysis reads it, the row's own key already covers an
-- insert, and converting ~40,000 timestamps doubled the cost of the largest scan.
--
-- The cost is comparable to the 044 definition: about 0.2 s on 5,000 entities with
-- 40,000 annotations, and up to 1.7 times the 044 time in the slowest measurement.
--
-- EFFECT ON DEPLOYMENT
-- --------------------
-- The value changes once for every installation. Existing snapshots then read as
-- `source_version_mismatch`: the public analysis pages answer 503 until the worker
-- has rebuilt them. The rebuild is enqueued by the startup bootstrap.
--
-- The column and the set of tables the view reads are unchanged, so the MCP
-- grants stay as they are. The canonical hash in
-- api/functions/mcp-readonly-contract.R was updated from real MySQL 8.4 output.
--
-- Idempotent: CREATE OR REPLACE VIEW.

CREATE OR REPLACE ALGORITHM = UNDEFINED DEFINER = CURRENT_USER SQL SECURITY DEFINER
VIEW `mcp_public_analysis_source_version` AS
SELECT SHA2(CONCAT_WS('|',
  (SELECT CONCAT(COUNT(*), ':', HEX(BIT_XOR(UNHEX(SHA2(CONCAT_WS('|',
      e.`entity_id`, COALESCE(e.`hgnc_id`, ''), COALESCE(e.`symbol`, ''),
      COALESCE(e.`hpo_mode_of_inheritance_term`, ''), COALESCE(e.`ndd_phenotype`, -1),
      COALESCE(e.`category`, '')), 256)))))
    FROM `ndd_entity_view` e),
  (SELECT CONCAT(COUNT(*), ':', HEX(BIT_XOR(UNHEX(SHA2(CONCAT_WS('|',
      r.`review_id`, COALESCE(r.`entity_id`, -1), UNIX_TIMESTAMP(r.`review_date`)), 256)))))
    FROM `ndd_entity_review` r
    WHERE r.`is_primary` = 1 AND r.`review_approved` = 1),
  (SELECT CONCAT(COUNT(*), ':', HEX(BIT_XOR(UNHEX(SHA2(CONCAT_WS('|',
      rpc.`review_phenotype_id`, rpc.`review_id`, COALESCE(rpc.`entity_id`, -1),
      COALESCE(rpc.`phenotype_id`, ''), COALESCE(rpc.`modifier_id`, -1)), 256)))))
    FROM `ndd_review_phenotype_connect` rpc
    JOIN `ndd_entity_review` r ON r.`review_id` = rpc.`review_id`
    WHERE rpc.`is_active` = 1 AND r.`is_primary` = 1 AND r.`review_approved` = 1),
  (SELECT CONCAT(COUNT(*), ':', HEX(BIT_XOR(UNHEX(SHA2(CONCAT_WS('|',
      s.`status_id`, COALESCE(s.`entity_id`, -1), COALESCE(s.`category_id`, -1),
      UNIX_TIMESTAMP(s.`status_date`)), 256)))))
    FROM `ndd_entity_status` s
    WHERE s.`is_active` = 1 AND s.`status_approved` = 1)
), 256) AS `source_data_version`;
