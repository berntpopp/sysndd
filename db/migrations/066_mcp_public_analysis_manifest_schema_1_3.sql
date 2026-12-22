-- 066_mcp_public_analysis_manifest_schema_1_3.sql
--
-- Let mcp_public_analysis_manifest accept analysis snapshots of schema 1.3 only.
--
-- WHY
-- ---
-- ANALYSIS_SNAPSHOT_SCHEMA_VERSION (api/functions/analysis-snapshot-presets.R)
-- went from 1.2 to 1.3. Since migration 060 a snapshot is only current when its
-- source version matches, and a worker reads that version from the database. A
-- worker that still runs the previous release during an upgrade therefore stamps
-- the new source version on results of the old code. The schema version comes
-- from the worker's own code, so it tells the two apart.
--
-- The REST reader compares the schema version with its constant. The MCP account
-- cannot, so this view carries the value. Both must change together.
--
-- Columns, gates and source tables are the same as in 044, so grants stay as they
-- are. The canonical hash in api/functions/mcp-readonly-contract.R was updated
-- from real MySQL 8.4 output.
--
-- Idempotent: CREATE OR REPLACE VIEW.

CREATE OR REPLACE ALGORITHM = UNDEFINED DEFINER = CURRENT_USER SQL SECURITY DEFINER
VIEW `mcp_public_analysis_manifest` AS
SELECT m.`snapshot_id`, m.`analysis_type`, m.`parameter_hash`, m.`schema_version`,
       m.`data_class`, m.`generated_at`, m.`activated_at`, m.`stale_after`,
       m.`source_data_version`, m.`parameters_json`, m.`payload_hash`,
       m.`algorithm_name`, m.`algorithm_version`, m.`row_counts_json`
FROM `analysis_snapshot_manifest` m
JOIN `mcp_public_analysis_source_version` sv
  ON m.`source_data_version` = sv.`source_data_version`
WHERE m.`public_ready` = 1 AND m.`status` = 'public_ready'
  AND m.`stale_after` IS NOT NULL AND m.`stale_after` > UTC_TIMESTAMP()
  AND m.`source_data_version` = sv.`source_data_version`
  AND m.`schema_version` = '1.3';
