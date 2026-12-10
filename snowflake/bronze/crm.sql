-- Step 2, bronze: the CRM extract (clients, households, advisors, branches, notes), as delivered.
-- Run as SYSADMIN, which owns the bronze tables. Safe to rerun.
-- See design plan, Part B.
--
-- The CRM sends JSON, one record per line, and each record lands whole in raw. The four columns
-- after it say which file and line each record came from.
-- Client, household and note records hold personal data, so raw carries the PII tag with the
-- value RAW_RECORD, which masks the whole record for every role except the transform service.
-- Advisor and branch records hold employee and office data and stay untagged.
-- Each tag is set after the CREATE, so a rerun puts back a tag that was removed.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CRM_CLIENTS (
  raw                 VARIANT,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'CRM client records, one JSON record per row, as delivered';
ALTER TABLE WEALTH.BRONZE.CRM_CLIENTS
  MODIFY COLUMN raw SET TAG GOVERNANCE.TAGS.PII = 'RAW_RECORD';

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CRM_HOUSEHOLDS (
  raw                 VARIANT,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'CRM household records, one JSON record per row, as delivered';
ALTER TABLE WEALTH.BRONZE.CRM_HOUSEHOLDS
  MODIFY COLUMN raw SET TAG GOVERNANCE.TAGS.PII = 'RAW_RECORD';

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CRM_NOTES (
  raw                 VARIANT,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'CRM notes and emails, one JSON record per row, as delivered';
ALTER TABLE WEALTH.BRONZE.CRM_NOTES
  MODIFY COLUMN raw SET TAG GOVERNANCE.TAGS.PII = 'RAW_RECORD';

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CRM_ADVISORS (
  raw                 VARIANT,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'CRM advisor records, one JSON record per row, as delivered';

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CRM_BRANCHES (
  raw                 VARIANT,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'CRM branch records, one JSON record per row, as delivered';
