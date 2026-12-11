-- Step 2, bronze: client call transcripts from the firm's call recording system, as delivered.
-- Run as SYSADMIN, which owns the bronze tables. Safe to rerun.
-- See the spec, source 14.
--
-- The recording system sends JSON, one call per line, and each record lands whole in raw. The four
-- columns after it say which file and line each record came from.
-- A transcript is a client speaking, sometimes giving their tax ID or date of birth to prove who
-- they are, so raw carries the PII tag with the value RAW_RECORD, which masks the whole record for
-- every role except the transform service.
-- The tag is set after the CREATE, so a rerun puts back a tag that was removed.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.PHONE_CALLS (
  raw                 VARIANT,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Client call transcripts, one JSON record per row, as delivered';
ALTER TABLE WEALTH.BRONZE.PHONE_CALLS
  MODIFY COLUMN raw SET TAG GOVERNANCE.TAGS.PII = 'RAW_RECORD';
