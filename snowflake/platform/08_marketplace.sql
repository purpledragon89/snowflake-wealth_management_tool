-- Step 2, script 08: lets the transform service read the free Marketplace listing.
-- Run as ACCOUNTADMIN, which got the listing in Snowsight and so owns its database. Safe to rerun.
-- Variable (snowflake/run_step2.sh passes it): marketplace_db, the listing's database name,
-- SNOWFLAKE_CURATED_DATA_FREE by default.
-- See design plan, Part A. Only the transform service reads the listing, through dbt sources;
-- everyone else reads the silver copies.

USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

-- Stop with a clear message if the listing hasn't been got yet, or was given another name.
EXECUTE IMMEDIATE $$
DECLARE
  found INTEGER;
  not_got EXCEPTION (-20001, 'The Marketplace database <% marketplace_db %> is missing. Get "Snowflake Curated Data (Free)" in Snowsight as ACCOUNTADMIN, then rerun 08.');
BEGIN
  SHOW DATABASES LIKE '<% marketplace_db %>';
  SELECT COUNT_IF("kind" = 'IMPORTED DATABASE') INTO :found FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (found = 0) THEN
    RAISE not_got;
  END IF;
  RETURN 'Found <% marketplace_db %>';
END;
$$;

GRANT IMPORTED PRIVILEGES ON DATABASE IDENTIFIER('<% marketplace_db %>') TO ROLE TRANSFORM_SERVICE;
