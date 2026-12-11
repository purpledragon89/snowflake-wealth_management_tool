-- Step 2, bronze: one row for each file the flow loaded or tried to load.
-- Run as SYSADMIN, which owns the bronze tables. Safe to rerun.
-- See design plan, Part B, "Load audit".
--
-- The flow writes these rows from COPY's result, as the ingest service. COPY reports each file as
-- LOADED or LOAD_FAILED; the flow records:
--   LOADED     COPY loaded the file, and rows_loaded equals rows_expected (0 for a header-only file);
--   REJECTED   COPY skipped the file (LOAD_FAILED), and first_error says why, with its quoted
--              text removed, since COPY quotes the value it couldn't read;
--   TRUNCATED  COPY loaded the file, but rows_loaded differs from rows_expected.
-- A date is complete when every file in its manifest has a LOADED row. A rerun that finds every
-- file already loaded gets "0 files processed" from COPY and writes no rows.
-- flow_run_id is empty for loads run by hand, outside Prefect.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.LOAD_AUDIT (
  file_name           VARCHAR       NOT NULL,
  source              VARCHAR       NOT NULL,
  entity              VARCHAR       NOT NULL,
  business_date       DATE          NOT NULL,
  file_version        NUMBER        NOT NULL,
  status              VARCHAR       NOT NULL,
  rows_expected       NUMBER,
  rows_parsed         NUMBER,
  rows_loaded         NUMBER,
  first_error         VARCHAR,
  flow_run_id         VARCHAR,
  audited_at          TIMESTAMP_TZ  NOT NULL
)
COMMENT = 'One row per file the flow loaded or tried to load: LOADED, REJECTED or TRUNCATED';
