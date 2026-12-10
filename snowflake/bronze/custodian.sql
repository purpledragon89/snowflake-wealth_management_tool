-- Step 2, bronze: the custodian's daily files (accounts, positions, transactions), as delivered.
-- Run as SYSADMIN, which owns the bronze tables. Safe to rerun.
-- See design plan, Part B.
--
-- Every file column is text, so a bad value still loads and silver decides what to do with it.
-- The four columns after them say which file and row each record came from.
-- Columns that hold account numbers carry the PII tag, which masks them for every role except
-- the transform service. Each tag is set after the CREATE rather than inside it, so a rerun
-- puts back a tag that was removed.
-- The grants from step 1 already cover new bronze tables: the ingest service inserts, and the
-- transform service reads.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CUSTODIAN_ACCOUNTS (
  account_number      VARCHAR,
  custodian_id        VARCHAR,
  household_id        VARCHAR,
  client_id           VARCHAR,
  account_type        VARCHAR,
  opened_on           VARCHAR,
  model_portfolio     VARCHAR,
  status              VARCHAR,
  updated_at          VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Custodian accounts file, one row per account per delivery, as delivered';
ALTER TABLE WEALTH.BRONZE.CUSTODIAN_ACCOUNTS
  MODIFY COLUMN account_number SET TAG GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER';

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CUSTODIAN_POSITIONS (
  business_date       VARCHAR,
  account_number      VARCHAR,
  ticker              VARCHAR,
  quantity            VARCHAR,
  cost_basis_total    VARCHAR,
  market_value        VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Custodian positions file, one row per holding at the end of each business date, as delivered';
ALTER TABLE WEALTH.BRONZE.CUSTODIAN_POSITIONS
  MODIFY COLUMN account_number SET TAG GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER';

-- The transactions file splits the account number into an office code and an account number,
-- the way many custodians do, so both halves are tagged.
CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CUSTODIAN_TRANSACTIONS (
  transaction_id      VARCHAR,
  business_date       VARCHAR,
  office_code         VARCHAR,
  account_no          VARCHAR,
  type                VARCHAR,
  ticker              VARCHAR,
  quantity            VARCHAR,
  price               VARCHAR,
  amount              VARCHAR,
  method              VARCHAR,
  trade_date          VARCHAR,
  trade_time          VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Custodian transactions file, one row per transaction, as delivered';
ALTER TABLE WEALTH.BRONZE.CUSTODIAN_TRANSACTIONS
  MODIFY COLUMN office_code SET TAG GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER';
ALTER TABLE WEALTH.BRONZE.CUSTODIAN_TRANSACTIONS
  MODIFY COLUMN account_no SET TAG GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER';
