-- Migration 065: settings an administrator changes at run time for LLM summaries
--
-- The Gemini model chosen on the LLM administration page was kept in one API
-- process and never reached the workers that generate the summaries. This table
-- is shared by all processes and survives restarts.
--
-- setting_key is a fixed name used by the code (currently only 'gemini_model').
-- updated_by is the user_id of the administrator who made the last change.

CREATE TABLE IF NOT EXISTS llm_settings (
  setting_key VARCHAR(64) NOT NULL,
  setting_value VARCHAR(255) NOT NULL,
  updated_by INT NULL,
  updated_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (setting_key)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
