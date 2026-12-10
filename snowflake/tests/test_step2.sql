-- Step 2 test: checks the Marketplace grant and the bronze tables, and loads small test files
-- the way the flow will. Throwaway: later steps of step 2 add their checks here.
-- snowflake/run_step2.sh makes the test files and runs it after the scripts. To run it alone:
--   dir=$(mktemp -d)
--   snowflake/tests/make_step2_files.sh "$dir"
--   snow sql -c wealth_admin -f snowflake/tests/test_step2.sql -D marketplace_db=SNOWFLAKE_CURATED_DATA_FREE \
--     -D files_dir="$dir" -D universe_size=103
-- Run it as your admin login, which holds ACCOUNTADMIN.
--
-- Each check prints rows that start with PASS, FAIL or SKIP and a colon. Some checks pin down
-- what COPY does, such as how it names a file and what it reports on a rerun, because the
-- loading code in step 5 relies on it.
-- A check that should be refused runs inside a block that catches the error. It passes only on
-- an access error: SQLSTATE 42501, insufficient privileges, or error 2003, an object that
-- doesn't exist or isn't authorized. Any other error fails the check and shows its number.
-- A statement that errors outside a block stops the run: fix the cause and rerun.
--
-- The loading checks load the test files into ZZ_TEST copies of two bronze tables, as the
-- ingest service, with the COPY options the flow uses (design plan, Part B). Everything the
-- test makes is named ZZ_TEST or zz_test, and it removes all of it first, in case an earlier
-- run stopped partway, and again at the end.
--
-- The checks under "After the backfill" print SKIP until step 5 loads the price history. Later
-- steps add the rest of design plan Part E's list: PRICES_DAILY against MARKET_HOLIDAYS and the
-- 40% move (step 6), each entity's row counts (step 11) and the mappings (step 12).

USE SECONDARY ROLES NONE;

------------------------------------------------------------------------------------------
-- Clean up after an earlier run
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
DROP TABLE IF EXISTS WEALTH.BRONZE.ZZ_TEST_PRICES;
DROP TABLE IF EXISTS WEALTH.BRONZE.ZZ_TEST_CLIENTS;
REMOVE @WEALTH.LANDING.BATCH_STAGE/zz_test/;

------------------------------------------------------------------------------------------
-- Marketplace (script 08): only the transform service reads the listing
------------------------------------------------------------------------------------------
USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;
EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n
  FROM (SELECT 1 FROM <% marketplace_db %>.PUBLIC_DATA_FREE.SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES LIMIT 1);
  RETURN IFF(n = 1,
    'PASS: the transform service can read the Marketplace filings',
    'FAIL: the transform service read no rows from the Marketplace filings');
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: the transform service can''t read the Marketplace filings: error '
      || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM;
END;
$$;

USE ROLE INGEST_SERVICE;
USE WAREHOUSE INGEST_WH;
EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n
  FROM (SELECT 1 FROM <% marketplace_db %>.PUBLIC_DATA_FREE.SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES LIMIT 1);
  RETURN 'FAIL: the ingest service can read the Marketplace filings';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE = 2003),
      'PASS: the ingest service can''t read the Marketplace filings (error ' || SQLCODE || ')',
      'FAIL: reading the Marketplace filings as the ingest service gave error '
        || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM);
END;
$$;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;
EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n
  FROM (SELECT 1 FROM <% marketplace_db %>.PUBLIC_DATA_FREE.SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES LIMIT 1);
  RETURN 'FAIL: the advisor role can read the Marketplace filings';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE = 2003),
      'PASS: the advisor role can''t read the Marketplace filings (error ' || SQLCODE || ')',
      'FAIL: reading the Marketplace filings as the advisor role gave error '
        || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM);
END;
$$;

------------------------------------------------------------------------------------------
-- Bronze objects (snowflake/bronze/)
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;

-- Each batch table has its file's columns, in the file's order, then the four file columns.
WITH expected AS (
  SELECT * FROM VALUES
    ('CUSTODIAN_ACCOUNTS',           'ACCOUNT_NUMBER,CUSTODIAN_ID,HOUSEHOLD_ID,CLIENT_ID,ACCOUNT_TYPE,OPENED_ON,MODEL_PORTFOLIO,STATUS,UPDATED_AT'),
    ('CUSTODIAN_POSITIONS',          'BUSINESS_DATE,ACCOUNT_NUMBER,TICKER,QUANTITY,COST_BASIS_TOTAL,MARKET_VALUE'),
    ('CUSTODIAN_TRANSACTIONS',       'TRANSACTION_ID,BUSINESS_DATE,OFFICE_CODE,ACCOUNT_NO,TYPE,TICKER,QUANTITY,PRICE,AMOUNT,METHOD,TRADE_DATE,TRADE_TIME'),
    ('COMPLIANCE_FLAGS',             'FLAG_ID,ACCOUNT_NUMBER,HOUSEHOLD_ID,PATTERN,DETECTED_ON,WINDOW_START,WINDOW_END,TOTAL_AMOUNT,STATUS'),
    ('COMPLIANCE_FLAG_TRANSACTIONS', 'FLAG_ID,TRANSACTION_ID'),
    ('CRM_CLIENTS',                  'RAW'),
    ('CRM_HOUSEHOLDS',               'RAW'),
    ('CRM_ADVISORS',                 'RAW'),
    ('CRM_BRANCHES',                 'RAW'),
    ('CRM_NOTES',                    'RAW'),
    ('YAHOO_PRICES',                 'TICKER,PRICE_DATE,OPEN,HIGH,LOW,CLOSE,ADJ_CLOSE,VOLUME'),
    ('YAHOO_ACTIONS',                'TICKER,ACTION_DATE,ACTION_TYPE,VALUE')
    AS e (table_name, column_list)
),
actual AS (
  SELECT table_name, LISTAGG(column_name, ',') WITHIN GROUP (ORDER BY ordinal_position) AS column_list
  FROM WEALTH.INFORMATION_SCHEMA.COLUMNS
  WHERE table_schema = 'BRONZE'
  GROUP BY table_name
),
problems AS (
  SELECT e.table_name || IFF(a.table_name IS NULL, ' is missing', ' has ' || a.column_list) AS problem
  FROM expected e
  LEFT JOIN actual a ON a.table_name = e.table_name
  WHERE a.column_list IS DISTINCT FROM e.column_list || ',_FILE_NAME,_FILE_ROW_NUMBER,_FILE_LAST_MODIFIED,_LOADED_AT'
)
SELECT IFF(COUNT(*) = 0,
  'PASS: the 12 bronze batch tables have their file''s columns in order, then the four file columns',
  'FAIL: ' || LISTAGG(problem, '; ')) AS result
FROM problems;

-- Every file column is text, so nothing is rejected for its type, and raw is VARIANT.
SELECT IFF(COUNT(*) = 0,
  'PASS: bronze file columns are text, raw is VARIANT, and the four file columns have their types',
  'FAIL: ' || LISTAGG(table_name || '.' || column_name || ' is ' || data_type, '; ')) AS result
FROM WEALTH.INFORMATION_SCHEMA.COLUMNS
WHERE table_schema = 'BRONZE'
  AND table_name IN ('CUSTODIAN_ACCOUNTS', 'CUSTODIAN_POSITIONS', 'CUSTODIAN_TRANSACTIONS',
                     'COMPLIANCE_FLAGS', 'COMPLIANCE_FLAG_TRANSACTIONS', 'CRM_CLIENTS',
                     'CRM_HOUSEHOLDS', 'CRM_ADVISORS', 'CRM_BRANCHES', 'CRM_NOTES',
                     'YAHOO_PRICES', 'YAHOO_ACTIONS')
  AND data_type <> CASE column_name
                     WHEN '_FILE_NAME'          THEN 'TEXT'
                     WHEN '_FILE_ROW_NUMBER'    THEN 'NUMBER'
                     WHEN '_FILE_LAST_MODIFIED' THEN 'TIMESTAMP_NTZ'
                     WHEN '_LOADED_AT'          THEN 'TIMESTAMP_LTZ'
                     WHEN 'RAW'                 THEN 'VARIANT'
                     ELSE 'TEXT'
                   END;

SELECT IFF(column_list = 'FILE_NAME TEXT NOT NULL, SOURCE TEXT NOT NULL, ENTITY TEXT NOT NULL, '
                      || 'BUSINESS_DATE DATE NOT NULL, FILE_VERSION NUMBER NOT NULL, STATUS TEXT NOT NULL, '
                      || 'ROWS_EXPECTED NUMBER, ROWS_PARSED NUMBER, ROWS_LOADED NUMBER, FIRST_ERROR TEXT, '
                      || 'FLOW_RUN_ID TEXT, AUDITED_AT TIMESTAMP_TZ NOT NULL',
  'PASS: LOAD_AUDIT has its typed columns',
  'FAIL: LOAD_AUDIT has ' || COALESCE(column_list, 'no columns')) AS result
FROM (
  SELECT LISTAGG(column_name || ' ' || data_type || IFF(is_nullable = 'NO', ' NOT NULL', ''), ', ')
           WITHIN GROUP (ORDER BY ordinal_position) AS column_list
  FROM WEALTH.INFORMATION_SCHEMA.COLUMNS
  WHERE table_schema = 'BRONZE' AND table_name = 'LOAD_AUDIT'
);

-- Exactly these columns carry a tag: no other column of any bronze table, so the market data
-- tables and LOAD_AUDIT carry none.
WITH expected AS (
  SELECT * FROM VALUES
    ('CUSTODIAN_ACCOUNTS',     'ACCOUNT_NUMBER', 'GOVERNANCE.TAGS.PII', 'ACCOUNT_NUMBER'),
    ('CUSTODIAN_POSITIONS',    'ACCOUNT_NUMBER', 'GOVERNANCE.TAGS.PII', 'ACCOUNT_NUMBER'),
    ('CUSTODIAN_TRANSACTIONS', 'OFFICE_CODE',    'GOVERNANCE.TAGS.PII', 'ACCOUNT_NUMBER'),
    ('CUSTODIAN_TRANSACTIONS', 'ACCOUNT_NO',     'GOVERNANCE.TAGS.PII', 'ACCOUNT_NUMBER'),
    ('COMPLIANCE_FLAGS',       'ACCOUNT_NUMBER', 'GOVERNANCE.TAGS.PII', 'ACCOUNT_NUMBER'),
    ('CRM_CLIENTS',            'RAW',            'GOVERNANCE.TAGS.PII', 'RAW_RECORD'),
    ('CRM_HOUSEHOLDS',         'RAW',            'GOVERNANCE.TAGS.PII', 'RAW_RECORD'),
    ('CRM_NOTES',              'RAW',            'GOVERNANCE.TAGS.PII', 'RAW_RECORD')
    AS e (table_name, column_name, tag, tag_value)
),
refs AS (
  SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CUSTODIAN_ACCOUNTS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CUSTODIAN_POSITIONS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CUSTODIAN_TRANSACTIONS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.COMPLIANCE_FLAGS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.COMPLIANCE_FLAG_TRANSACTIONS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CRM_CLIENTS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CRM_HOUSEHOLDS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CRM_ADVISORS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CRM_BRANCHES', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.CRM_NOTES', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.YAHOO_PRICES', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.YAHOO_ACTIONS', 'table'))
  UNION ALL SELECT * FROM TABLE(WEALTH.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('WEALTH.BRONZE.LOAD_AUDIT', 'table'))
),
actual AS (
  SELECT object_name AS table_name, column_name,
         tag_database || '.' || tag_schema || '.' || tag_name AS tag, tag_value
  FROM refs
),
problems AS (
  SELECT COALESCE(e.table_name, a.table_name) || '.' || COALESCE(e.column_name, a.column_name) || ' '
      || CASE
           WHEN a.tag IS NULL THEN 'is missing ' || e.tag || ' = ' || e.tag_value
           WHEN e.tag IS NULL THEN 'has an unexpected ' || a.tag || ' = ' || a.tag_value
           ELSE 'has ' || a.tag || ' = ' || a.tag_value || ', expected ' || e.tag_value
         END AS problem
  FROM expected e
  FULL OUTER JOIN actual a
    ON a.table_name = e.table_name AND a.column_name = e.column_name AND a.tag = e.tag
  WHERE a.tag_value IS DISTINCT FROM e.tag_value
)
SELECT IFF(COUNT(*) = 0,
  'PASS: the PII tag is on the 8 account-number and raw-record columns, and no other bronze column carries a tag',
  'FAIL: ' || LISTAGG(problem, '; ')) AS result
FROM problems;

WITH refs AS (
  SELECT 'COMPLIANCE_FLAGS' AS table_name, policy_db, policy_name, ref_arg_column_names
  FROM TABLE(WEALTH.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'WEALTH.BRONZE.COMPLIANCE_FLAGS', REF_ENTITY_DOMAIN => 'TABLE'))
  WHERE policy_kind = 'ROW_ACCESS_POLICY'
  UNION ALL
  SELECT 'COMPLIANCE_FLAG_TRANSACTIONS', policy_db, policy_name, ref_arg_column_names
  FROM TABLE(WEALTH.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'WEALTH.BRONZE.COMPLIANCE_FLAG_TRANSACTIONS', REF_ENTITY_DOMAIN => 'TABLE'))
  WHERE policy_kind = 'ROW_ACCESS_POLICY'
)
SELECT IFF(COUNT(*) = 2
           AND COUNT_IF(policy_db = 'GOVERNANCE' AND policy_name = 'AML_ONLY'
                        AND ref_arg_column_names ILIKE '%FLAG_ID%') = 2,
  'PASS: both bronze flags tables carry AML_ONLY on flag_id',
  'FAIL: bronze flags tables carry '
    || COALESCE(NULLIF(LISTAGG(table_name || ': ' || policy_name || ' on ' || ref_arg_column_names, '; '), ''),
                'no row access policy')) AS result
FROM refs;

------------------------------------------------------------------------------------------
-- Loading: test files into ZZ_TEST copies of YAHOO_PRICES and CRM_CLIENTS
------------------------------------------------------------------------------------------
-- The step 1 future grants give these new tables to the ingest service to insert into and to
-- the transform service to read, as they do for every bronze table.
CREATE TABLE WEALTH.BRONZE.ZZ_TEST_PRICES LIKE WEALTH.BRONZE.YAHOO_PRICES;
CREATE TABLE WEALTH.BRONZE.ZZ_TEST_CLIENTS LIKE WEALTH.BRONZE.CRM_CLIENTS;

USE ROLE INGEST_SERVICE;
USE WAREHOUSE INGEST_WH;

-- The files are gzip already, so PUT sends them as they are.
PUT 'file://<% files_dir %>/*' @WEALTH.LANDING.BATCH_STAGE/zz_test/ AUTO_COMPRESS = FALSE OVERWRITE = TRUE;
LIST @WEALTH.LANDING.BATCH_STAGE/zz_test/;
SELECT IFF(COUNT(*) = 8,
  'PASS: the ingest service uploaded the 8 test files',
  'FAIL: the stage holds ' || COUNT(*) || ' test files: ' || COALESCE(LISTAGG("name", ', '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- The flow's CSV COPY (design plan, Part B), with every prices test file at once.
COPY INTO WEALTH.BRONZE.ZZ_TEST_PRICES
  FROM @WEALTH.LANDING.BATCH_STAGE
  FILES = ('zz_test/prices_good.csv.gz', 'zz_test/prices_reordered.csv.gz', 'zz_test/prices_bad_date.csv.gz',
           'zz_test/prices_short_row.csv.gz', 'zz_test/prices_header_only.csv.gz', 'zz_test/prices_corrupt.csv.gz')
  FILE_FORMAT = (FORMAT_NAME = 'WEALTH.LANDING.CSV_WITH_HEADER')
  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
  INCLUDE_METADATA = (_file_name = METADATA$FILENAME, _file_row_number = METADATA$FILE_ROW_NUMBER,
                      _file_last_modified = METADATA$FILE_LAST_MODIFIED, _loaded_at = METADATA$START_SCAN_TIME)
  ON_ERROR = SKIP_FILE;
SET copy_prices = LAST_QUERY_ID();

-- What COPY reported for each file: the flow turns these into LOAD_AUDIT rows. A NULL count
-- means any number.
SELECT IFF(passed, 'PASS: ', 'FAIL: ') || what || ': COPY reports '
       || COALESCE(copy_status || ' with ' || parsed || ' parsed and ' || loaded || ' loaded', 'nothing for this file')
       || IFF(first_error IS NULL, '', ' (' || first_error || ')')
       || IFF(passed, '', ', expected ' || want_status || ' with ' || want_loaded || ' loaded') AS result
FROM (
  SELECT e.what, e.want_status, e.want_loaded,
         r."status" AS copy_status, r."rows_parsed" AS parsed, r."rows_loaded" AS loaded, r."first_error" AS first_error,
         COALESCE(r."status" = e.want_status AND r."rows_loaded" = e.want_loaded
                  AND (e.want_parsed IS NULL OR r."rows_parsed" = e.want_parsed), FALSE) AS passed
  FROM (SELECT * FROM VALUES
          ('prices_good.csv.gz',        'LOADED',      3,    3, 'the test prices file loads'),
          ('prices_reordered.csv.gz',   'LOADED',      1,    1, 'a file with its columns in another order loads'),
          ('prices_bad_date.csv.gz',    'LOADED',      1,    1, 'a file with a bad date loads'),
          ('prices_short_row.csv.gz',   'LOAD_FAILED', NULL, 0, 'a file with a short row is skipped whole'),
          ('prices_header_only.csv.gz', 'LOADED',      0,    0, 'a header-only file loads, with 0 rows'),
          ('prices_corrupt.csv.gz',     'LOAD_FAILED', NULL, 0, 'a corrupt gzip file is skipped whole')
          AS v (file_name, want_status, want_parsed, want_loaded, what)) e
  LEFT JOIN TABLE(RESULT_SCAN($copy_prices)) r ON ENDSWITH(r."file", e.file_name)
)
ORDER BY result;

-- COPY puts the stage's name in front of the path, so the flow strips it to match the manifest.
SELECT IFF(COUNT(*) = 1 AND MAX("file") = 'batch_stage/zz_test/prices_good.csv.gz',
  'PASS: COPY names each file batch_stage/ and then its path within the stage',
  'FAIL: COPY names the test prices file ' || COALESCE(MAX("file"), 'nothing')
    || ', expected batch_stage/zz_test/prices_good.csv.gz') AS result
FROM TABLE(RESULT_SCAN($copy_prices))
WHERE ENDSWITH("file", 'prices_good.csv.gz');

-- The flow's JSON COPY (design plan, Part B): one VARIANT, with the file columns added by the query.
COPY INTO WEALTH.BRONZE.ZZ_TEST_CLIENTS (raw, _file_name, _file_row_number, _file_last_modified, _loaded_at)
  FROM (SELECT $1, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER,
               METADATA$FILE_LAST_MODIFIED, METADATA$START_SCAN_TIME
        FROM @WEALTH.LANDING.BATCH_STAGE)
  FILES = ('zz_test/clients_good.json.gz', 'zz_test/clients_malformed.json.gz')
  FILE_FORMAT = (FORMAT_NAME = 'WEALTH.LANDING.JSON_LINES')
  ON_ERROR = SKIP_FILE;
SET copy_clients = LAST_QUERY_ID();

SELECT IFF(passed, 'PASS: ', 'FAIL: ') || what || ': COPY reports '
       || COALESCE(copy_status || ' with ' || parsed || ' parsed and ' || loaded || ' loaded', 'nothing for this file')
       || IFF(first_error IS NULL, '', ' (' || first_error || ')')
       || IFF(passed, '', ', expected ' || want_status || ' with ' || want_loaded || ' loaded') AS result
FROM (
  SELECT e.what, e.want_status, e.want_loaded,
         r."status" AS copy_status, r."rows_parsed" AS parsed, r."rows_loaded" AS loaded, r."first_error" AS first_error,
         COALESCE(r."status" = e.want_status AND r."rows_loaded" = e.want_loaded, FALSE) AS passed
  FROM (SELECT * FROM VALUES
          ('clients_good.json.gz',      'LOADED',      2, 'a JSON file loads'),
          ('clients_malformed.json.gz', 'LOAD_FAILED', 0, 'a malformed JSON file is skipped whole')
          AS v (file_name, want_status, want_loaded, what)) e
  LEFT JOIN TABLE(RESULT_SCAN($copy_clients)) r ON ENDSWITH(r."file", e.file_name)
)
ORDER BY result;

-- The ingest service loads bronze but can't read what it loaded.
EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM WEALTH.BRONZE.ZZ_TEST_PRICES;
  RETURN 'FAIL: the ingest service can read the bronze table it loaded (' || n || ' rows)';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE = 2003),
      'PASS: the ingest service can insert into bronze but can''t read it (error ' || SQLCODE || ')',
      'FAIL: reading bronze as the ingest service gave error '
        || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM);
END;
$$;

-- A rerun: COPY the four files that loaded, again. Load history skips each one, the header-only
-- file included, and COPY reports it as LOAD_SKIPPED. The skipped files are left out: they never
-- loaded, so a rerun tries them again.
COPY INTO WEALTH.BRONZE.ZZ_TEST_PRICES
  FROM @WEALTH.LANDING.BATCH_STAGE
  FILES = ('zz_test/prices_good.csv.gz', 'zz_test/prices_reordered.csv.gz', 'zz_test/prices_bad_date.csv.gz',
           'zz_test/prices_header_only.csv.gz')
  FILE_FORMAT = (FORMAT_NAME = 'WEALTH.LANDING.CSV_WITH_HEADER')
  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
  INCLUDE_METADATA = (_file_name = METADATA$FILENAME, _file_row_number = METADATA$FILE_ROW_NUMBER,
                      _file_last_modified = METADATA$FILE_LAST_MODIFIED, _loaded_at = METADATA$START_SCAN_TIME)
  ON_ERROR = SKIP_FILE;
SELECT IFF(COUNT(*) = 4
           AND COUNT_IF("status" = 'LOAD_SKIPPED' AND "rows_loaded" = 0
                        AND "first_error" ILIKE 'File was loaded before%') = 4,
  'PASS: a second COPY of the 4 loaded CSV files loads nothing and reports each as LOAD_SKIPPED',
  'FAIL: a second COPY of the 4 loaded CSV files reported '
    || LISTAGG(TO_VARCHAR(OBJECT_CONSTRUCT(*)), '; ')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

COPY INTO WEALTH.BRONZE.ZZ_TEST_CLIENTS (raw, _file_name, _file_row_number, _file_last_modified, _loaded_at)
  FROM (SELECT $1, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER,
               METADATA$FILE_LAST_MODIFIED, METADATA$START_SCAN_TIME
        FROM @WEALTH.LANDING.BATCH_STAGE)
  FILES = ('zz_test/clients_good.json.gz')
  FILE_FORMAT = (FORMAT_NAME = 'WEALTH.LANDING.JSON_LINES')
  ON_ERROR = SKIP_FILE;
SELECT IFF(COUNT(*) = 1
           AND COUNT_IF("status" = 'LOAD_SKIPPED' AND "rows_loaded" = 0
                        AND "first_error" ILIKE 'File was loaded before%') = 1,
  'PASS: a second COPY of the loaded JSON file loads nothing and reports it as LOAD_SKIPPED',
  'FAIL: a second COPY of the loaded JSON file reported '
    || LISTAGG(TO_VARCHAR(OBJECT_CONSTRUCT(*)), '; ')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- What landed, read as the transform service, which reads bronze for dbt.
USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;

SELECT IFF(COUNT(*) = 3 AND COUNT(DISTINCT ticker) = 3 AND COUNT(DISTINCT _file_row_number) = 3
           AND COUNT_IF(_file_row_number IS NULL OR _file_last_modified IS NULL OR _loaded_at IS NULL) = 0
           AND COUNT_IF(ticker = 'ZZTA' AND price_date = '2026-09-04' AND open = '100.5' AND high = '102.25'
                        AND low = '99.75' AND close = '101.25' AND adj_close = '100.98765432101234'
                        AND volume = '1200') = 1,
  'PASS: the transform service reads the test prices file: one row per ticker, text kept exactly, file columns filled',
  'FAIL: rows from the test prices file are '
    || COALESCE(NULLIF(LISTAGG(TO_VARCHAR(OBJECT_CONSTRUCT(*)), '; '), ''), 'none')) AS result
FROM WEALTH.BRONZE.ZZ_TEST_PRICES
WHERE ENDSWITH(_file_name, 'prices_good.csv.gz');

-- _file_name is the path within the stage, as the manifest writes it, so audit rows join to it.
SELECT IFF(MAX(_file_name) = 'zz_test/prices_good.csv.gz' AND MIN(_file_row_number) = 1,
  'PASS: _file_name holds the path within the stage, and data rows count from 1 after the header',
  'FAIL: _file_name holds ' || COALESCE(MAX(_file_name), 'nothing') || ' and the first data row is row '
    || COALESCE(TO_VARCHAR(MIN(_file_row_number)), 'none')
    || ', expected zz_test/prices_good.csv.gz and row 1') AS result
FROM WEALTH.BRONZE.ZZ_TEST_PRICES
WHERE ENDSWITH(_file_name, 'prices_good.csv.gz');

SELECT IFF(COUNT(*) = 1
           AND COUNT_IF(ticker = 'ZZTD' AND price_date = '2026-09-04' AND open = '4.1' AND high = '4.5'
                        AND low = '4.0' AND close = '4.25' AND adj_close = '4.2' AND volume = '400') = 1,
  'PASS: columns in another order land by header name',
  'FAIL: rows from the reordered file are '
    || COALESCE(NULLIF(LISTAGG(TO_VARCHAR(OBJECT_CONSTRUCT(*)), '; '), ''), 'none')) AS result
FROM WEALTH.BRONZE.ZZ_TEST_PRICES
WHERE ENDSWITH(_file_name, 'prices_reordered.csv.gz');

SELECT IFF(COUNT(*) = 1 AND COUNT_IF(ticker = 'ZZTE' AND price_date = '2026-13-45' AND close = '5.25') = 1,
  'PASS: a bad date loads as text, for silver to reject',
  'FAIL: rows from the bad-date file are '
    || COALESCE(NULLIF(LISTAGG(TO_VARCHAR(OBJECT_CONSTRUCT(*)), '; '), ''), 'none')) AS result
FROM WEALTH.BRONZE.ZZ_TEST_PRICES
WHERE ENDSWITH(_file_name, 'prices_bad_date.csv.gz');

-- With the header parsed, a row with fewer fields than the header fails its whole file, so even
-- the full row before it (ZZTF) must be absent.
SELECT IFF(COUNT(*) = 0,
  'PASS: the short-row file added no rows, not even its full row',
  'FAIL: the short-row file added ' || COUNT(*) || ' rows') AS result
FROM WEALTH.BRONZE.ZZ_TEST_PRICES
WHERE ENDSWITH(_file_name, 'prices_short_row.csv.gz') OR ticker IN ('ZZTF', 'ZZTG');

SELECT IFF(COUNT(*) = 0,
  'PASS: the corrupt gzip file added no rows',
  'FAIL: the corrupt gzip file added ' || COUNT(*) || ' rows') AS result
FROM WEALTH.BRONZE.ZZ_TEST_PRICES
WHERE ENDSWITH(_file_name, 'prices_corrupt.csv.gz');

SELECT IFF(COUNT(*) = 2 AND COUNT(DISTINCT _file_row_number) = 2
           AND COUNT_IF(_file_row_number IS NULL OR _file_last_modified IS NULL OR _loaded_at IS NULL) = 0
           AND COUNT_IF(raw:client_id::VARCHAR = 'ZZTEST-C1' AND raw:status::VARCHAR = 'ACTIVE'
                        AND ARRAY_SIZE(raw:tags) = 1) = 1,
  'PASS: the JSON file loaded each line into raw, with the four file columns filled',
  'FAIL: rows from the JSON file are '
    || COALESCE(NULLIF(LISTAGG(TO_VARCHAR(OBJECT_CONSTRUCT(*)), '; '), ''), 'none')) AS result
FROM WEALTH.BRONZE.ZZ_TEST_CLIENTS
WHERE ENDSWITH(_file_name, 'clients_good.json.gz');

-- The malformed file's first line is good JSON, so a row for ZZTEST-C3 would mean COPY loaded
-- part of the file.
SELECT IFF(COUNT(*) = 0,
  'PASS: the malformed JSON file added no rows, not even its good first line',
  'FAIL: the malformed JSON file added ' || COUNT(*) || ' rows') AS result
FROM WEALTH.BRONZE.ZZ_TEST_CLIENTS
WHERE ENDSWITH(_file_name, 'clients_malformed.json.gz') OR raw:client_id::VARCHAR = 'ZZTEST-C3';

-- 3 + 1 + 1 + 0 price rows and 2 client rows, as before the second COPY.
SELECT IFF(prices = 5 AND clients = 2,
  'PASS: after the second COPY the test tables still hold 5 price rows and 2 client rows',
  'FAIL: after the second COPY the test tables hold ' || prices || ' price rows and ' || clients
    || ' client rows, expected 5 and 2') AS result
FROM (SELECT (SELECT COUNT(*) FROM WEALTH.BRONZE.ZZ_TEST_PRICES) AS prices,
             (SELECT COUNT(*) FROM WEALTH.BRONZE.ZZ_TEST_CLIENTS) AS clients);

------------------------------------------------------------------------------------------
-- After the backfill: the real price history. SKIP until step 5 loads it.
------------------------------------------------------------------------------------------
SELECT CASE
    WHEN (SELECT COUNT(*) FROM WEALTH.BRONZE.YAHOO_PRICES) = 0
      THEN 'SKIP: no file row is loaded twice (no prices loaded yet)'
    WHEN COUNT(*) = 0
      THEN 'PASS: no file row is loaded twice in YAHOO_PRICES or YAHOO_ACTIONS'
    ELSE 'FAIL: ' || COUNT(*) || ' file rows are loaded more than once, such as ' || MIN(file_row)
  END AS result
FROM (
  SELECT _file_name || ' row ' || _file_row_number AS file_row
  FROM WEALTH.BRONZE.YAHOO_PRICES GROUP BY _file_name, _file_row_number HAVING COUNT(*) > 1
  UNION ALL
  SELECT _file_name || ' row ' || _file_row_number
  FROM WEALTH.BRONZE.YAHOO_ACTIONS GROUP BY _file_name, _file_row_number HAVING COUNT(*) > 1
);

SELECT CASE
    WHEN COUNT(*) = 0 THEN 'SKIP: every price row''s date is its file''s date (no prices loaded yet)'
    WHEN COUNT_IF(wrong) = 0 THEN 'PASS: every price row''s date is the business date in its file name'
    ELSE 'FAIL: ' || COUNT_IF(wrong) || ' price rows have a date other than their file''s, such as '
      || MIN(IFF(wrong, ticker || ' ' || price_date || ' in ' || _file_name, NULL))
  END AS result
FROM (
  SELECT ticker, price_date, _file_name,
         price_date IS DISTINCT FROM REGEXP_SUBSTR(_file_name, '\\d{4}-\\d{2}-\\d{2}') AS wrong
  FROM WEALTH.BRONZE.YAHOO_PRICES
);

SELECT CASE
    WHEN COUNT(*) = 0 THEN 'SKIP: every price date has <% universe_size %> closes (no prices loaded yet)'
    WHEN COUNT_IF(closes <> <% universe_size %>) = 0
      THEN 'PASS: each of the ' || COUNT(*) || ' price dates has a close for all <% universe_size %> universe tickers'
    ELSE 'FAIL: ' || COUNT_IF(closes <> <% universe_size %>) || ' price dates don''t have <% universe_size %> closes, such as '
      || MIN(IFF(closes <> <% universe_size %>, price_date || ' (' || closes || ')', NULL))
  END AS result
FROM (
  SELECT price_date, COUNT(DISTINCT IFF(close IS NOT NULL, ticker, NULL)) AS closes
  FROM WEALTH.BRONZE.YAHOO_PRICES
  GROUP BY price_date
);

SELECT CASE
    WHEN COUNT(*) = 0 THEN 'SKIP: every close is within 0.0001 of a whole cent (no prices loaded yet)'
    WHEN COUNT_IF(off) = 0 THEN 'PASS: every close is a number within 0.0001 of a whole cent'
    ELSE 'FAIL: ' || COUNT_IF(off) || ' closes are not within 0.0001 of a whole cent, such as '
      || MIN(IFF(off, ticker || ' ' || price_date || ' ' || COALESCE(close, 'empty'), NULL))
  END AS result
FROM (
  SELECT ticker, price_date, close,
         COALESCE(ABS(TRY_TO_DOUBLE(close) - ROUND(TRY_TO_DOUBLE(close), 2)) > 0.0001, TRUE) AS off
  FROM WEALTH.BRONZE.YAHOO_PRICES
);

-- Every ticker in the Yahoo files is a universe ticker, because the fetcher writes no others.
SELECT CASE
    WHEN (SELECT COUNT(*) FROM WEALTH.BRONZE.YAHOO_PRICES) = 0
      THEN 'SKIP: no universe ticker split (no prices loaded yet)'
    WHEN COUNT(*) = 0 THEN 'PASS: no universe ticker has a split in the loaded window'
    ELSE 'FAIL: these split, so Decision 8 drops them from the universe: '
      || LISTAGG(DISTINCT ticker || ' on ' || action_date, ', ')
  END AS result
FROM WEALTH.BRONZE.YAHOO_ACTIONS
WHERE action_type = 'SPLIT';

SELECT CASE
    WHEN COUNT(*) = 0 THEN 'SKIP: every loaded Yahoo file has a LOADED audit row (no prices loaded yet)'
    WHEN COUNT_IF(a.file_name IS NULL) = 0
      THEN 'PASS: each of the ' || COUNT(*) || ' loaded Yahoo files has a LOADED audit row'
    ELSE 'FAIL: ' || COUNT_IF(a.file_name IS NULL) || ' loaded Yahoo files have no LOADED audit row, such as '
      || MIN(IFF(a.file_name IS NULL, f._file_name, NULL))
  END AS result
FROM (SELECT _file_name FROM WEALTH.BRONZE.YAHOO_PRICES
      UNION
      SELECT _file_name FROM WEALTH.BRONZE.YAHOO_ACTIONS) f
LEFT JOIN (SELECT DISTINCT file_name FROM WEALTH.BRONZE.LOAD_AUDIT WHERE status = 'LOADED') a
  ON a.file_name = f._file_name;

------------------------------------------------------------------------------------------
-- Clean up
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
DROP TABLE IF EXISTS WEALTH.BRONZE.ZZ_TEST_PRICES;
DROP TABLE IF EXISTS WEALTH.BRONZE.ZZ_TEST_CLIENTS;
REMOVE @WEALTH.LANDING.BATCH_STAGE/zz_test/;
UNSET (copy_prices, copy_clients);

SELECT 'Step 2 test finished.' AS result;
