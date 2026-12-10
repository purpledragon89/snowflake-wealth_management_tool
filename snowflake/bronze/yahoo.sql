-- Step 2, bronze: daily prices and corporate actions from Yahoo Finance, as the fetcher wrote them.
-- Run as SYSADMIN, which owns the bronze tables. Safe to rerun.
-- See design plan, Part B and Part G, and pipeline/src/wealth_pipeline/market.py, whose
-- PRICE_COLUMNS and ACTION_COLUMNS are these columns' names.
--
-- These load like the custodian files: CSV, every column as text, matched by header name.
-- Public market data, so nothing is tagged.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.YAHOO_PRICES (
  ticker              VARCHAR,
  price_date          VARCHAR,
  open                VARCHAR,
  high                VARCHAR,
  low                 VARCHAR,
  close               VARCHAR,
  adj_close           VARCHAR,
  volume              VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Yahoo Finance daily prices, one row per ticker per trading day, unadjusted except adj_close';

-- action_type is DIVIDEND, SPLIT or CAPITAL_GAIN. Each file holds the ten trading days up to
-- its business date, so the same action arrives in up to ten files; silver keeps one.
CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.YAHOO_ACTIONS (
  ticker              VARCHAR,
  action_date         VARCHAR,
  action_type         VARCHAR,
  value               VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
)
COMMENT = 'Yahoo Finance dividends, splits and fund capital gains, for the ten trading days to each file''s date';
