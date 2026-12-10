-- Step 1, script 04: databases, schemas, stages and file formats.
-- Run as SYSADMIN, after 03. Safe to rerun.
-- See README: Architecture decisions (database layout), Sources and landing.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE DATABASE IF NOT EXISTS WEALTH
  COMMENT = 'Wealth-management warehouse: landing, bronze, silver, gold, AML, AI and app';
DROP SCHEMA IF EXISTS WEALTH.PUBLIC;

-- One managed-access schema per layer: only SYSADMIN, the schema owner, can grant access to
-- what's inside, never the role that built an object.
CREATE SCHEMA IF NOT EXISTS WEALTH.LANDING WITH MANAGED ACCESS COMMENT = 'Stages for batch files and documents';
CREATE SCHEMA IF NOT EXISTS WEALTH.BRONZE  WITH MANAGED ACCESS COMMENT = 'Sources as they arrived. Append-only.';
CREATE SCHEMA IF NOT EXISTS WEALTH.SILVER  WITH MANAGED ACCESS COMMENT = 'Clean, typed tables, one per entity';
CREATE SCHEMA IF NOT EXISTS WEALTH.GOLD    WITH MANAGED ACCESS COMMENT = 'Business-ready data. People read secure views only.';
CREATE SCHEMA IF NOT EXISTS WEALTH.AML     WITH MANAGED ACCESS COMMENT = 'Suspicious-activity views. The AML officer only.';
CREATE SCHEMA IF NOT EXISTS WEALTH.AI      WITH MANAGED ACCESS COMMENT = 'Filing research, search services, semantic view and agent';
CREATE SCHEMA IF NOT EXISTS WEALTH.APP     WITH MANAGED ACCESS COMMENT = 'Review queue, its procedures and the review app';

-- Turns managed access back on if anyone switched it off.
ALTER SCHEMA WEALTH.LANDING ENABLE MANAGED ACCESS;
ALTER SCHEMA WEALTH.BRONZE  ENABLE MANAGED ACCESS;
ALTER SCHEMA WEALTH.SILVER  ENABLE MANAGED ACCESS;
ALTER SCHEMA WEALTH.GOLD    ENABLE MANAGED ACCESS;
ALTER SCHEMA WEALTH.AML     ENABLE MANAGED ACCESS;
ALTER SCHEMA WEALTH.AI      ENABLE MANAGED ACCESS;
ALTER SCHEMA WEALTH.APP     ENABLE MANAGED ACCESS;

-- Stages. Their directory tables refresh on their own when files arrive, so the flows and
-- AI_EXTRACT see new files without an ALTER STAGE ... REFRESH. A stage's encryption can't be
-- changed after it's created: to change it, drop the stage while it's empty and rerun.
CREATE STAGE IF NOT EXISTS WEALTH.LANDING.BATCH_STAGE
  DIRECTORY = (ENABLE = TRUE AUTO_REFRESH = TRUE)
  COMMENT = 'Batch CSV and JSON files, in folders by source, entity and business date';
CREATE STAGE IF NOT EXISTS WEALTH.LANDING.DOCS_STAGE
  DIRECTORY = (ENABLE = TRUE AUTO_REFRESH = TRUE)
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  COMMENT = 'Investment policy statement PDFs. Server-side encryption, which AI_PARSE_DOCUMENT requires.';

-- File formats. CSV columns are matched by header name, and INCLUDE_METADATA requires
-- ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE (README: Bronze). A row with fewer fields than the
-- header still fails its whole file, as the step 2 test shows. Spaces are kept,
-- because some planted problems are leading spaces that silver must clean.
-- CREATE adds a missing format, and ALTER puts its options back to what is written here.
CREATE FILE FORMAT IF NOT EXISTS WEALTH.LANDING.CSV_WITH_HEADER TYPE = CSV;
ALTER FILE FORMAT WEALTH.LANDING.CSV_WITH_HEADER SET
  PARSE_HEADER = TRUE
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE
  TRIM_SPACE = FALSE
  COMMENT = 'Batch CSV files with a header row';
CREATE FILE FORMAT IF NOT EXISTS WEALTH.LANDING.JSON_LINES TYPE = JSON;
ALTER FILE FORMAT WEALTH.LANDING.JSON_LINES SET
  COMMENT = 'Batch JSON files, one record per line';

-- SECURITYADMIN sets the HOUSEHOLD_ROWS tag on the GOLD schema in script 05.
GRANT USAGE ON DATABASE WEALTH      TO ROLE SECURITYADMIN;
GRANT USAGE ON SCHEMA   WEALTH.GOLD TO ROLE SECURITYADMIN;

-- GOVERNANCE: SYSADMIN creates it, and script 05 hands it to SECURITYADMIN. On a rerun
-- SYSADMIN no longer owns it but still has USAGE on it (script 05), so this is skipped.
CREATE DATABASE IF NOT EXISTS GOVERNANCE
  COMMENT = 'Tags, policies, access mappings and audit views. Owned by SECURITYADMIN.';
