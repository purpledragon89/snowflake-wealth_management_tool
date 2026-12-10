-- Step 2, bronze: the compliance system's suspicious-activity flags, as delivered.
-- Run as SYSADMIN, which owns the bronze tables and holds APPLY on the PII tag and on the
-- AML_ONLY row access policy (step 1, 05_governance.sql). Safe to rerun.
-- See design plan, Part B.
--
-- Most days the flags file has only its header row, so these tables grow slowly.
-- AML_ONLY on flag_id hides every row from every role except the transform service and the AML
-- officer, outside an agent session. It goes on both tables, so the link table can't show which
-- transactions were flagged.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.COMPLIANCE_FLAGS (
  flag_id             VARCHAR,
  account_number      VARCHAR,
  household_id        VARCHAR,
  pattern             VARCHAR,
  detected_on         VARCHAR,
  window_start        VARCHAR,
  window_end          VARCHAR,
  total_amount        VARCHAR,
  status              VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Suspicious-activity flags, one row per flag, as delivered';
ALTER TABLE WEALTH.BRONZE.COMPLIANCE_FLAGS
  MODIFY COLUMN account_number SET TAG GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER';

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.COMPLIANCE_FLAG_TRANSACTIONS (
  flag_id             VARCHAR,
  transaction_id      VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'The transactions behind each suspicious-activity flag, one row per pair, as delivered';

-- Add AML_ONLY to each flags table that doesn't carry it yet. Adding a policy a table already
-- carries is an error, so the block checks first and a rerun skips it. Any other error stops
-- the run, including another row access policy already on the table.
EXECUTE IMMEDIATE $$
DECLARE
  on_flags INTEGER;
  on_links INTEGER;
  added VARCHAR DEFAULT '';
BEGIN
  SELECT COUNT(*) INTO :on_flags
  FROM TABLE(WEALTH.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'WEALTH.BRONZE.COMPLIANCE_FLAGS', REF_ENTITY_DOMAIN => 'TABLE'))
  WHERE policy_kind = 'ROW_ACCESS_POLICY' AND policy_name = 'AML_ONLY';
  IF (on_flags = 0) THEN
    ALTER TABLE WEALTH.BRONZE.COMPLIANCE_FLAGS
      ADD ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY ON (flag_id);
    added := added || ' COMPLIANCE_FLAGS';
  END IF;

  SELECT COUNT(*) INTO :on_links
  FROM TABLE(WEALTH.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'WEALTH.BRONZE.COMPLIANCE_FLAG_TRANSACTIONS', REF_ENTITY_DOMAIN => 'TABLE'))
  WHERE policy_kind = 'ROW_ACCESS_POLICY' AND policy_name = 'AML_ONLY';
  IF (on_links = 0) THEN
    ALTER TABLE WEALTH.BRONZE.COMPLIANCE_FLAG_TRANSACTIONS
      ADD ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY ON (flag_id);
    added := added || ' COMPLIANCE_FLAG_TRANSACTIONS';
  END IF;

  IF (added = '') THEN
    RETURN 'Skipped: both bronze flags tables already carry AML_ONLY';
  END IF;
  RETURN 'Added AML_ONLY to' || added;
END;
$$;
