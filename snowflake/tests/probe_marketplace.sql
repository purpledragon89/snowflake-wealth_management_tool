-- Step 2 probe: what the free Marketplace listing holds, and how far behind it is.
-- Read-only. Run as ACCOUNTADMIN, which owns the listing's database until 08 grants it on:
--   snow sql -c wealth_admin -f snowflake/tests/probe_marketplace.sql -D marketplace_db=SNOWFLAKE_CURATED_DATA_FREE
-- Results from 2026-12-09 are recorded in docs/plan-step2-data-sources.md, Part A.

USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;
USE SCHEMA IDENTIFIER('<% marketplace_db %>.PUBLIC_DATA_FREE');

-- The gate for Decision 1: more than one trading day behind means prices come from yfinance.
SELECT 'INFO: latest close' AS check_name, ticker, MAX(date) AS latest,
       DATEDIFF(day, MAX(date), CURRENT_DATE()) AS days_behind
FROM STOCK_PRICE_TIMESERIES
WHERE ticker IN ('SPY', 'AAPL') AND variable_name = 'Post-Market Close'
GROUP BY ticker
ORDER BY ticker;

-- Whether the filings lag too.
SELECT 'INFO: latest filing' AS check_name, 'SEC_CORPORATE_REPORT_INDEX' AS source, MAX(filed_date) AS latest
FROM SEC_CORPORATE_REPORT_INDEX
UNION ALL
SELECT 'INFO: latest filing', 'SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES', MAX(filed_date)
FROM SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES;

-- Apple's last two 10-Ks, and whether each has Item 1A and Item 7 as their own rows.
SELECT 'INFO: AAPL 10-K items' AS check_name, filed_date, item_number, item_title,
       LENGTH(plaintext_content) AS text_length
FROM SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES
WHERE cik = '0000320193'
  AND form_type = '10-K'
  AND item_number IN ('PART I, Item 1A', 'PART II, Item 7')
QUALIFY DENSE_RANK() OVER (ORDER BY filed_date DESC) <= 2
ORDER BY filed_date DESC, item_number;
