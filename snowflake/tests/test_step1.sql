-- Step 1 test: checks what scripts 01 to 07 set up. Throwaway: the next step brings its own.
-- snowflake/run_step1.sh runs it after the scripts. To run it alone:
--   snow sql -c wealth_admin -f snowflake/tests/test_step1.sql
-- Run it as your admin login, which holds ACCOUNTADMIN.
--
-- Each check prints one row that starts with PASS or FAIL and a colon. A check that should be
-- refused runs inside a block that catches the error. It passes only on an access error:
--   * SQLSTATE 42501, insufficient privileges;
--   * error 2003, an object that doesn't exist or isn't authorized (SQLSTATE 02000 for a
--     database or schema, 42S02 for a table);
--   * error 391707, a stage given to DIRECTORY() that doesn't exist or isn't authorized;
--   * for the AML officer's AI call only, error 2139, an unknown function (see that check).
-- Its PASS row shows the error it got. Any other error fails the check and shows its number,
-- so a typo can't pass as a refusal. A statement that errors outside a block stops the run:
-- fix the cause and rerun.
--
-- To see what a person sees, the script gives your own user temporary mapping rows, then
-- switches roles. With no secondary roles, each USE ROLE acts as that role alone. Everything
-- it makes is named ZZ_TEST, and it removes all of it first, in case an earlier run stopped
-- partway, and again at the end.
--
-- Not tested here: IS_AGENT_ACTIVATED needs an agent session (the AI layer tests it), and
-- READ SESSION inside the review app needs the app (the app step tests it).

USE SECONDARY ROLES NONE;

------------------------------------------------------------------------------------------
-- Clean up after an earlier run
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
DROP VIEW  IF EXISTS WEALTH.GOLD.ZZ_TEST_CLIENTS;
DROP TABLE IF EXISTS WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE;
DROP VIEW  IF EXISTS WEALTH.AML.ZZ_TEST_FLAGS;
DROP TABLE IF EXISTS WEALTH.SILVER.ZZ_TEST_FLAGS;
DROP TABLE IF EXISTS WEALTH.BRONZE.ZZ_TEST_EVENTS;
DROP TASK  IF EXISTS WEALTH.APP.ZZ_TEST_TASK;
DROP ROLE  IF EXISTS ZZ_TEST_PRODUCING_BM;
REMOVE @WEALTH.LANDING.BATCH_STAGE/zz_test/;
REMOVE @WEALTH.LANDING.DOCS_STAGE/zz_test/;
REVOKE USAGE ON SCHEMA WEALTH.AML FROM ROLE ADVISOR;

USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DROP TAG IF EXISTS GOVERNANCE.TAGS.ZZ_TEST_TAG;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD WHERE advisor_id LIKE 'ADV-ZZTEST%';
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_BRANCH WHERE advisor_id LIKE 'ADV-ZZTEST%';

------------------------------------------------------------------------------------------
-- Account settings and account-level grants (scripts 01 and 07)
------------------------------------------------------------------------------------------
USE ROLE ACCOUNTADMIN;
USE WAREHOUSE ADMIN_WH;

SHOW PARAMETERS LIKE 'CORTEX_ENABLED_CROSS_REGION' IN ACCOUNT;
SELECT IFF(MAX("value") = 'AWS_US',
  'PASS: Cortex may process prompts in AWS US regions only',
  'FAIL: CORTEX_ENABLED_CROSS_REGION is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'TIMEZONE' IN ACCOUNT;
SELECT IFF(MAX("value") = 'America/Denver',
  'PASS: the account time zone is America/Denver',
  'FAIL: the account time zone is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.CORTEX_USER;
SELECT IFF(
    COUNT_IF("grantee_name" IN ('TRANSFORM_SERVICE', 'SEARCH_OWNER', 'DRAFTING_SERVICE',
                                'ADVISOR', 'BRANCH_MANAGER', 'COMPLIANCE_OFFICER')) = 6
    AND COUNT_IF("grantee_name" IN ('PUBLIC', 'AML_OFFICER')) = 0,
  'PASS: CORTEX_USER goes to the six roles that call AI features, not PUBLIC or the AML officer',
  'FAIL: CORTEX_USER is granted to ' || COALESCE(LISTAGG("grantee_name", ', '), 'no role')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- COPILOT_USER may not exist in every account; if it doesn't, PUBLIC can't hold it.
EXECUTE IMMEDIATE $$
DECLARE
  found INTEGER;
  n INTEGER;
BEGIN
  SHOW DATABASE ROLES LIKE 'COPILOT_USER' IN DATABASE SNOWFLAKE;
  SELECT COUNT(*) INTO :found FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (found = 0) THEN
    RETURN 'PASS: this account has no COPILOT_USER role for PUBLIC to hold';
  END IF;
  SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.COPILOT_USER;
  SELECT COUNT_IF("grantee_name" = 'PUBLIC') INTO :n FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (n = 0) THEN
    RETURN 'PASS: PUBLIC no longer holds COPILOT_USER';
  END IF;
  RETURN 'FAIL: PUBLIC still holds COPILOT_USER';
END;
$$;

SHOW GRANTS ON ACCOUNT;
SELECT IFF(COUNT(*) = 0,
  'PASS: SYSADMIN, SECURITYADMIN, the review app and drafting hold their account privileges',
  'FAIL: missing account privileges: ' || LISTAGG(e.privilege || ' to ' || e.grantee, ', ')) AS result
FROM (
  SELECT column1 AS privilege, column2 AS grantee
  FROM VALUES
    ('CREATE ROLE', 'SYSADMIN'),
    ('CREATE USER', 'SYSADMIN'),
    ('APPLY TAG', 'SECURITYADMIN'),
    ('APPLY MASKING POLICY', 'SECURITYADMIN'),
    ('APPLY ROW ACCESS POLICY', 'SECURITYADMIN'),
    ('READ SESSION', 'REVIEW_APP'),
    ('EXECUTE TASK', 'DRAFTING_SERVICE')
) AS e
LEFT JOIN (
  SELECT "privilege" AS privilege, "grantee_name" AS grantee
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
) AS a
  ON a.privilege = e.privilege AND a.grantee = e.grantee
WHERE a.privilege IS NULL;

-- Only ACCOUNTADMIN adds Marketplace listings, so SYSADMIN holds neither listing privilege.
SHOW GRANTS ON ACCOUNT;
SELECT IFF(COUNT(*) = 0,
  'PASS: SYSADMIN cannot add Marketplace listings; ACCOUNTADMIN adds them',
  'FAIL: SYSADMIN holds ' || LISTAGG("privilege" || ' (granted by ' || "granted_by" || ')', ', ')
    || ' on the account') AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "grantee_name" = 'SYSADMIN' AND "privilege" IN ('IMPORT SHARE', 'IMPORT LISTING');

SHOW GRANTS TO ROLE SECURITYADMIN;
SELECT IFF(
    COUNT_IF("granted_on" = 'DATABASE_ROLE' AND "name" ILIKE '%GOVERNANCE_VIEWER') = 1
    AND COUNT_IF("granted_on" = 'DATABASE_ROLE' AND "name" ILIKE '%SECURITY_VIEWER') = 1,
  'PASS: SECURITYADMIN can read access history and grants to users',
  'FAIL: SECURITYADMIN holds these database roles: '
    || COALESCE(LISTAGG(IFF("granted_on" = 'DATABASE_ROLE', "name", NULL), ', '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

------------------------------------------------------------------------------------------
-- Roles and users (scripts 01 and 02)
------------------------------------------------------------------------------------------
SHOW GRANTS TO ROLE SYSADMIN;
SELECT IFF(COUNT(*) = 9,
  'PASS: all nine custom roles roll up to SYSADMIN',
  'FAIL: only these custom roles roll up to SYSADMIN: ' || COALESCE(LISTAGG("name", ', '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "granted_on" = 'ROLE' AND "privilege" = 'USAGE'
  AND "name" IN ('ADVISOR', 'BRANCH_MANAGER', 'COMPLIANCE_OFFICER', 'AML_OFFICER',
                 'INGEST_SERVICE', 'TRANSFORM_SERVICE', 'SEARCH_OWNER', 'DRAFTING_SERVICE', 'REVIEW_APP');

SET admin_user = '"' || CURRENT_USER() || '"';
DESCRIBE USER IDENTIFIER($admin_user);
SELECT IFF(
    MAX(IFF("property" = 'DEFAULT_ROLE', "value", NULL)) = 'SYSADMIN'
    AND MAX(IFF("property" = 'DEFAULT_WAREHOUSE', "value", NULL)) = 'ADMIN_WH'
    AND COALESCE(MAX(IFF("property" = 'DEFAULT_SECONDARY_ROLES', "value", NULL)), '[]') = '[]',
  'PASS: your login defaults to SYSADMIN on ADMIN_WH, with no secondary roles',
  'FAIL: your login defaults are role ' || COALESCE(MAX(IFF("property" = 'DEFAULT_ROLE', "value", NULL)), 'unset')
    || ', warehouse ' || COALESCE(MAX(IFF("property" = 'DEFAULT_WAREHOUSE', "value", NULL)), 'unset')
    || ', secondary roles ' || COALESCE(MAX(IFF("property" = 'DEFAULT_SECONDARY_ROLES', "value", NULL)), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW USERS LIKE 'SVC%';
SELECT IFF(COUNT_IF(ok) = 4,
  'PASS: four service users, each SERVICE type with a key, no password and its own role',
  'FAIL: service users not as expected: ' || COALESCE(LISTAGG(IFF(ok, NULL, detail), '; '), 'none found')) AS result
FROM (
  SELECT
    UPPER("type") = 'SERVICE'
      AND "has_rsa_public_key"::VARCHAR ILIKE 'true'
      AND COALESCE("has_password"::VARCHAR, 'false') NOT ILIKE 'true'
      AND "default_role" = CASE "name"
                             WHEN 'SVC_INGEST'    THEN 'INGEST_SERVICE'
                             WHEN 'SVC_TRANSFORM' THEN 'TRANSFORM_SERVICE'
                             WHEN 'SVC_SEARCH'    THEN 'SEARCH_OWNER'
                             WHEN 'SVC_DRAFTING'  THEN 'DRAFTING_SERVICE'
                           END AS ok,
    OBJECT_CONSTRUCT('name', "name", 'type', "type", 'key', "has_rsa_public_key",
                     'password', "has_password", 'role', "default_role")::VARCHAR AS detail
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
  WHERE "name" IN ('SVC_INGEST', 'SVC_TRANSFORM', 'SVC_SEARCH', 'SVC_DRAFTING')
);

SHOW PARAMETERS LIKE 'QUERY_TAG' IN USER SVC_INGEST;
SELECT IFF(MAX("value") = 'wealth:ingest', 'PASS: SVC_INGEST tags its queries wealth:ingest',
  'FAIL: SVC_INGEST query tag is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'QUERY_TAG' IN USER SVC_TRANSFORM;
SELECT IFF(MAX("value") = 'wealth:transform', 'PASS: SVC_TRANSFORM tags its queries wealth:transform',
  'FAIL: SVC_TRANSFORM query tag is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'QUERY_TAG' IN USER SVC_SEARCH;
SELECT IFF(MAX("value") = 'wealth:search', 'PASS: SVC_SEARCH tags its queries wealth:search',
  'FAIL: SVC_SEARCH query tag is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'QUERY_TAG' IN USER SVC_DRAFTING;
SELECT IFF(MAX("value") = 'wealth:drafting', 'PASS: SVC_DRAFTING tags its queries wealth:drafting',
  'FAIL: SVC_DRAFTING query tag is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW USERS LIKE 'DEMO%';
SELECT IFF(COUNT_IF(ok) = 5,
  'PASS: five demo users, each PERSON type with one default role on APP_WH',
  'FAIL: demo users not as expected: ' || COALESCE(LISTAGG(IFF(ok, NULL, detail), '; '), 'none found')) AS result
FROM (
  SELECT
    UPPER("type") = 'PERSON'
      AND "default_warehouse" = 'APP_WH'
      AND "default_role" = CASE "name"
                             WHEN 'DEMO_ADVISOR_A'      THEN 'ADVISOR'
                             WHEN 'DEMO_ADVISOR_B'      THEN 'ADVISOR'
                             WHEN 'DEMO_BRANCH_MANAGER' THEN 'BRANCH_MANAGER'
                             WHEN 'DEMO_COMPLIANCE'     THEN 'COMPLIANCE_OFFICER'
                             WHEN 'DEMO_AML_OFFICER'    THEN 'AML_OFFICER'
                           END AS ok,
    OBJECT_CONSTRUCT('name', "name", 'type', "type", 'warehouse', "default_warehouse",
                     'role', "default_role")::VARCHAR AS detail
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
  WHERE "name" IN ('DEMO_ADVISOR_A', 'DEMO_ADVISOR_B', 'DEMO_BRANCH_MANAGER', 'DEMO_COMPLIANCE', 'DEMO_AML_OFFICER')
);

------------------------------------------------------------------------------------------
-- Warehouses, cost tags, resource monitors and the budget (scripts 03, 06 and 07)
------------------------------------------------------------------------------------------
SHOW WAREHOUSES;
SELECT IFF(COUNT_IF(ok) = 5,
  'PASS: five standard X-Small warehouses that suspend after 60 seconds, each with its own resource monitor',
  'FAIL: warehouses not as expected: ' || COALESCE(LISTAGG(IFF(ok, NULL, detail), '; '), 'none found')) AS result
FROM (
  SELECT
    "type" = 'STANDARD'
      AND "size" = 'X-Small'
      AND "auto_suspend"::NUMBER = 60
      AND "auto_resume"::VARCHAR ILIKE 'true'
      AND "resource_monitor" = "name" || '_MONITOR'
      AND "owner" = 'SYSADMIN' AS ok,
    OBJECT_CONSTRUCT_KEEP_NULL('name', "name", 'type', "type", 'size', "size",
                               'auto_suspend', "auto_suspend", 'auto_resume', "auto_resume",
                               'monitor', "resource_monitor", 'owner', "owner")::VARCHAR AS detail
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
  WHERE "name" IN ('ADMIN_WH', 'INGEST_WH', 'TRANSFORM_WH', 'AI_WH', 'APP_WH')
);

SHOW PARAMETERS LIKE 'STATEMENT_TIMEOUT_IN_SECONDS' IN WAREHOUSE ADMIN_WH;
SELECT IFF(MAX("value") = '600', 'PASS: ADMIN_WH stops statements after 600 seconds',
  'FAIL: ADMIN_WH statement timeout is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'STATEMENT_TIMEOUT_IN_SECONDS' IN WAREHOUSE INGEST_WH;
SELECT IFF(MAX("value") = '900', 'PASS: INGEST_WH stops statements after 900 seconds',
  'FAIL: INGEST_WH statement timeout is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'STATEMENT_TIMEOUT_IN_SECONDS' IN WAREHOUSE TRANSFORM_WH;
SELECT IFF(MAX("value") = '1800', 'PASS: TRANSFORM_WH stops statements after 1800 seconds',
  'FAIL: TRANSFORM_WH statement timeout is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'STATEMENT_TIMEOUT_IN_SECONDS' IN WAREHOUSE AI_WH;
SELECT IFF(MAX("value") = '3600', 'PASS: AI_WH stops statements after 3600 seconds',
  'FAIL: AI_WH statement timeout is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW PARAMETERS LIKE 'STATEMENT_TIMEOUT_IN_SECONDS' IN WAREHOUSE APP_WH;
SELECT IFF(MAX("value") = '300', 'PASS: APP_WH stops statements after 300 seconds',
  'FAIL: APP_WH statement timeout is ' || COALESCE(MAX("value"), 'unset')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SELECT IFF(
    SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'ADMIN_WH', 'WAREHOUSE') = 'admin'
    AND SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'INGEST_WH', 'WAREHOUSE') = 'ingest'
    AND SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'TRANSFORM_WH', 'WAREHOUSE') = 'transform'
    AND SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'AI_WH', 'WAREHOUSE') = 'ai'
    AND SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'APP_WH', 'WAREHOUSE') = 'app',
  'PASS: each warehouse carries its cost center tag',
  'FAIL: cost center tags are ' || OBJECT_CONSTRUCT_KEEP_NULL(
      'ADMIN_WH',     SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'ADMIN_WH', 'WAREHOUSE'),
      'INGEST_WH',    SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'INGEST_WH', 'WAREHOUSE'),
      'TRANSFORM_WH', SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'TRANSFORM_WH', 'WAREHOUSE'),
      'AI_WH',        SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'AI_WH', 'WAREHOUSE'),
      'APP_WH',       SYSTEM$GET_TAG('GOVERNANCE.TAGS.COST_CENTER', 'APP_WH', 'WAREHOUSE'))::VARCHAR) AS result;

SHOW RESOURCE MONITORS;
SELECT IFF(COUNT_IF(ok) = 5,
  'PASS: five monthly resource monitors, 48 credits in all: notify at 75%, suspend at 100%, cancel at 110%',
  'FAIL: resource monitors not as expected: ' || COALESCE(LISTAGG(IFF(ok, NULL, detail), '; '), 'none found')) AS result
FROM (
  SELECT
    "credit_quota"::NUMBER = CASE "name"
                               WHEN 'TRANSFORM_WH_MONITOR' THEN 20
                               WHEN 'AI_WH_MONITOR'        THEN 10
                               WHEN 'APP_WH_MONITOR'       THEN 8
                               ELSE 5
                             END
      AND "frequency" = 'MONTHLY'
      AND "notify_at" = '75%'
      AND "suspend_at" = '100%'
      AND "suspend_immediately_at" = '110%' AS ok,
    OBJECT_CONSTRUCT('name', "name", 'quota', "credit_quota", 'frequency', "frequency",
                     'notify', "notify_at", 'suspend', "suspend_at",
                     'suspend_immediately', "suspend_immediately_at")::VARCHAR AS detail
  FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
  WHERE "name" IN ('TRANSFORM_WH_MONITOR', 'AI_WH_MONITOR', 'APP_WH_MONITOR', 'INGEST_WH_MONITOR', 'ADMIN_WH_MONITOR')
);

EXECUTE IMMEDIATE $$
DECLARE
  limit_credits NUMBER;
BEGIN
  CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!GET_SPENDING_LIMIT();
  SELECT $1 INTO :limit_credits FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (limit_credits = 100) THEN
    RETURN 'PASS: the account budget is 100 credits a month';
  END IF;
  RETURN 'FAIL: the account budget is ' || COALESCE(limit_credits::VARCHAR, 'unset');
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: could not read the account budget: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

------------------------------------------------------------------------------------------
-- Databases, schemas, stages and file formats (scripts 04 and 05)
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;

SHOW SCHEMAS IN DATABASE WEALTH;
SELECT IFF(
    COUNT_IF("name" IN ('LANDING', 'BRONZE', 'SILVER', 'GOLD', 'AML', 'AI', 'APP')
             AND "options" ILIKE '%MANAGED ACCESS%' AND "owner" = 'SYSADMIN') = 7
    AND COUNT_IF("name" NOT IN ('LANDING', 'BRONZE', 'SILVER', 'GOLD', 'AML', 'AI', 'APP', 'INFORMATION_SCHEMA')) = 0,
  'PASS: WEALTH has its seven managed-access schemas, owned by SYSADMIN, and no PUBLIC',
  'FAIL: WEALTH schemas are ' || LISTAGG("name" || ' (' || COALESCE("options", '') || ', ' || "owner" || ')', '; ')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW STAGES IN SCHEMA WEALTH.LANDING;
SELECT IFF(COUNT_IF("name" IN ('BATCH_STAGE', 'DOCS_STAGE') AND "directory_enabled" = 'Y') = 2,
  'PASS: the batch and documents stages exist, with directory tables',
  'FAIL: landing stages are ' || COALESCE(LISTAGG("name" || ' (directory ' || "directory_enabled" || ')', '; '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW FILE FORMATS IN SCHEMA WEALTH.LANDING;
SELECT IFF(COUNT_IF("name" IN ('CSV_WITH_HEADER', 'JSON_LINES')) = 2,
  'PASS: the CSV and JSON file formats exist',
  'FAIL: landing file formats are ' || COALESCE(LISTAGG("name", ', '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- SYSADMIN can use the governance objects but not create or change them.
EXECUTE IMMEDIATE $$
BEGIN
  CREATE TAG GOVERNANCE.TAGS.ZZ_TEST_TAG;
  RETURN 'FAIL: SYSADMIN created a tag in GOVERNANCE';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: SYSADMIN cannot create objects in GOVERNANCE (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: creating a tag as SYSADMIN failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

-- The comment is the one script 05 set, so nothing changes even if this is wrongly allowed.
EXECUTE IMMEDIATE $$
BEGIN
  ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_TEXT SET COMMENT = 'Text columns tagged PII';
  RETURN 'FAIL: SYSADMIN altered a masking policy';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: SYSADMIN cannot change a masking policy (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: altering a masking policy as SYSADMIN failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;

SHOW DATABASES;
SELECT IFF(COUNT_IF(("name" = 'WEALTH' AND "owner" = 'SYSADMIN')
                    OR ("name" = 'GOVERNANCE' AND "owner" = 'SECURITYADMIN')) = 2,
  'PASS: SYSADMIN owns WEALTH and SECURITYADMIN owns GOVERNANCE',
  'FAIL: owners are ' || COALESCE(LISTAGG(IFF("name" IN ('WEALTH', 'GOVERNANCE'), "name" || ' by ' || "owner", NULL), ', '), 'unknown')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW SCHEMAS IN DATABASE GOVERNANCE;
SELECT IFF(
    COUNT_IF("name" IN ('TAGS', 'POLICIES', 'ACCESS', 'AUDIT')
             AND "options" ILIKE '%MANAGED ACCESS%' AND "owner" = 'SECURITYADMIN') = 4
    AND COUNT_IF("name" NOT IN ('TAGS', 'POLICIES', 'ACCESS', 'AUDIT', 'INFORMATION_SCHEMA')) = 0,
  'PASS: GOVERNANCE has its four managed-access schemas, owned by SECURITYADMIN, and no PUBLIC',
  'FAIL: GOVERNANCE schemas are ' || LISTAGG("name" || ' (' || COALESCE("options", '') || ', ' || "owner" || ')', '; ')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SHOW TAGS IN SCHEMA GOVERNANCE.TAGS;
SELECT IFF(COUNT_IF("name" IN ('PII', 'HOUSEHOLD_ROWS', 'COST_CENTER')) = 3,
  'PASS: the PII, HOUSEHOLD_ROWS and COST_CENTER tags exist',
  'FAIL: tags are ' || COALESCE(LISTAGG("name", ', '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

-- A tagged column whose type has no policy on the tag isn't masked, so the tag must carry
-- all eight. The gold checks below show them masking a table.
SELECT IFF(COUNT_IF(policy_name IN ('PII_TEXT', 'PII_DATE', 'PII_VARIANT', 'PII_NUMBER', 'PII_FLOAT',
                                    'PII_TIMESTAMP_NTZ', 'PII_TIMESTAMP_LTZ', 'PII_TIMESTAMP_TZ')) = 8,
  'PASS: the PII tag carries all eight masking policies, one per data type',
  'FAIL: the PII tag carries ' || COALESCE(NULLIF(LISTAGG(policy_name, ', '), ''), 'no policies')) AS result
FROM TABLE(GOVERNANCE.INFORMATION_SCHEMA.POLICY_REFERENCES(
  REF_ENTITY_NAME => 'GOVERNANCE.TAGS.PII', REF_ENTITY_DOMAIN => 'TAG'));

SELECT IFF(COUNT_IF(policy_name = 'HOUSEHOLD_ROWS') = 1,
  'PASS: the HOUSEHOLD_ROWS tag carries the HOUSEHOLD_ROWS row access policy',
  'FAIL: the HOUSEHOLD_ROWS tag carries ' || COALESCE(NULLIF(LISTAGG(policy_name, ', '), ''), 'no policies')) AS result
FROM TABLE(GOVERNANCE.INFORMATION_SCHEMA.POLICY_REFERENCES(
  REF_ENTITY_NAME => 'GOVERNANCE.TAGS.HOUSEHOLD_ROWS', REF_ENTITY_DOMAIN => 'TAG'));

SHOW TABLES IN SCHEMA GOVERNANCE.ACCESS;
SELECT IFF(COUNT_IF("name" IN ('USER_MAP', 'ADVISOR_HOUSEHOLD', 'ADVISOR_BRANCH', 'ASSOCIATE_ADVISOR')) = 4,
  'PASS: the four mapping tables exist',
  'FAIL: mapping tables are ' || COALESCE(LISTAGG("name", ', '), 'none')) AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));

SELECT IFF(SYSTEM$GET_TAG('GOVERNANCE.TAGS.HOUSEHOLD_ROWS', 'WEALTH.GOLD', 'SCHEMA') = 'household_id',
  'PASS: the GOLD schema carries the HOUSEHOLD_ROWS tag',
  'FAIL: the GOLD schema HOUSEHOLD_ROWS tag is '
    || COALESCE(SYSTEM$GET_TAG('GOVERNANCE.TAGS.HOUSEHOLD_ROWS', 'WEALTH.GOLD', 'SCHEMA'), 'unset')) AS result;

------------------------------------------------------------------------------------------
-- Test mappings: your user starts as advisor ADV-ZZTEST, with household HH-ZZ001, in branch
-- BR-ZZ. ADV-ZZTEST3 is another advisor in the branch, with HH-ZZ003. HH-ZZ002 belongs to an
-- advisor outside the branch.
------------------------------------------------------------------------------------------
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, advisor_id)
  SELECT CURRENT_USER(), 'advisor', 'ADV-ZZTEST';
INSERT INTO GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD (advisor_id, household_id, relationship)
  VALUES ('ADV-ZZTEST', 'HH-ZZ001', 'primary'),
         ('ADV-ZZTEST2', 'HH-ZZ002', 'primary'),
         ('ADV-ZZTEST3', 'HH-ZZ003', 'primary');
INSERT INTO GOVERNANCE.ACCESS.ADVISOR_BRANCH (advisor_id, branch_id)
  VALUES ('ADV-ZZTEST', 'BR-ZZ'), ('ADV-ZZTEST3', 'BR-ZZ');

------------------------------------------------------------------------------------------
-- Landing and bronze (scripts 04 and 06): ingest only writes, transform only reads
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
CREATE TABLE WEALTH.BRONZE.ZZ_TEST_EVENTS (id INTEGER, payload VARCHAR);

USE ROLE INGEST_SERVICE;
USE WAREHOUSE INGEST_WH;

EXECUTE IMMEDIATE $$
BEGIN
  INSERT INTO WEALTH.BRONZE.ZZ_TEST_EVENTS VALUES (1, 'test');
  RETURN 'PASS: ingest can insert into a new bronze table';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: ingest cannot insert into bronze: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM WEALTH.BRONZE.ZZ_TEST_EVENTS;
  RETURN 'FAIL: ingest read bronze';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: ingest cannot read bronze (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading bronze as ingest failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  DELETE FROM WEALTH.BRONZE.ZZ_TEST_EVENTS;
  RETURN 'FAIL: ingest deleted from bronze';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: ingest cannot delete from bronze (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: deleting from bronze as ingest failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  TRUNCATE TABLE WEALTH.BRONZE.ZZ_TEST_EVENTS;
  RETURN 'FAIL: ingest truncated a bronze table';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: ingest cannot truncate bronze (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: truncating bronze as ingest failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  COPY INTO @WEALTH.LANDING.BATCH_STAGE/zz_test/ FROM (SELECT 1 AS x) FILE_FORMAT = (TYPE = CSV);
  COPY INTO @WEALTH.LANDING.DOCS_STAGE/zz_test/  FROM (SELECT 1 AS x) FILE_FORMAT = (TYPE = CSV);
  RETURN 'PASS: ingest can write files to both landing stages';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: ingest cannot write to the landing stages: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

-- The directory tables refresh on their own (AUTO_REFRESH), which may take a moment, so this
-- checks every five seconds for up to two minutes. Nothing here runs ALTER STAGE ... REFRESH.
EXECUTE IMMEDIATE $$
DECLARE
  batch_files INTEGER DEFAULT 0;
  docs_files INTEGER DEFAULT 0;
BEGIN
  FOR i IN 1 TO 24 DO
    SELECT COUNT(*) INTO :batch_files FROM DIRECTORY(@WEALTH.LANDING.BATCH_STAGE)
      WHERE relative_path LIKE 'zz_test/%';
    SELECT COUNT(*) INTO :docs_files FROM DIRECTORY(@WEALTH.LANDING.DOCS_STAGE)
      WHERE relative_path LIKE 'zz_test/%';
    IF (batch_files > 0 AND docs_files > 0) THEN
      RETURN 'PASS: both landing stages list a new file in their directory tables on their own, within '
        || (i * 5) || ' seconds';
    END IF;
    SELECT SYSTEM$WAIT(5);
  END FOR;
  RETURN 'FAIL: after two minutes the directory tables list ' || batch_files || ' new batch files and '
    || docs_files || ' new document files, expected at least one each. Check AUTO_REFRESH on the landing stages.';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: ingest cannot read the landing stages: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;

SELECT IFF(COUNT(*) = 1, 'PASS: transform can read bronze',
  'FAIL: transform read ' || COUNT(*) || ' bronze rows, expected 1') AS result
FROM WEALTH.BRONZE.ZZ_TEST_EVENTS;

EXECUTE IMMEDIATE $$
BEGIN
  DELETE FROM WEALTH.BRONZE.ZZ_TEST_EVENTS;
  RETURN 'FAIL: transform deleted from bronze';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: transform cannot delete from bronze (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: deleting from bronze as transform failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

EXECUTE IMMEDIATE $$
BEGIN
  INSERT INTO WEALTH.BRONZE.ZZ_TEST_EVENTS VALUES (2, 'test');
  RETURN 'FAIL: transform inserted into bronze';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: transform cannot insert into bronze (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: inserting into bronze as transform failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM DIRECTORY(@WEALTH.LANDING.DOCS_STAGE);
  RETURN 'PASS: transform can read the documents stage';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: transform cannot read the documents stage: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM DIRECTORY(@WEALTH.LANDING.BATCH_STAGE);
  RETURN 'FAIL: transform read the batch stage';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: transform cannot read the batch stage (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading the batch stage as transform failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM DIRECTORY(@WEALTH.LANDING.BATCH_STAGE);
  RETURN 'FAIL: an advisor read the batch stage';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: business roles cannot read the landing stages (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading the batch stage as an advisor failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

------------------------------------------------------------------------------------------
-- Gold: a test table and view built the way dbt will build them (scripts 05 and 06).
-- Columns are tagged when the table is created. The view filters through MY_HOUSEHOLDS and
-- wraps each sensitive column in its masking function, passing the row's household_id. The
-- schema tag adds the row policy. Three tagged columns of other types are left unwrapped on
-- purpose, so the tag's policies alone must mask them.
------------------------------------------------------------------------------------------
USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;

CREATE TABLE WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE (
  household_id   VARCHAR,
  tax_id         VARCHAR       WITH TAG (GOVERNANCE.TAGS.PII = 'TAX_ID'),
  date_of_birth  DATE          WITH TAG (GOVERNANCE.TAGS.PII = 'DATE_OF_BIRTH'),
  account_number VARCHAR       WITH TAG (GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER'),
  note           VARCHAR       WITH TAG (GOVERNANCE.TAGS.PII = 'UNREDACTED_TEXT'),
  raw_record     VARIANT       WITH TAG (GOVERNANCE.TAGS.PII = 'RAW_RECORD'),
  tax_id_number  NUMBER        WITH TAG (GOVERNANCE.TAGS.PII = 'TAX_ID'),
  born_at        TIMESTAMP_NTZ WITH TAG (GOVERNANCE.TAGS.PII = 'DATE_OF_BIRTH')
);
INSERT INTO WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE
  SELECT column1, column2, column3::DATE, column4, column5, PARSE_JSON(column6), column7, column8::TIMESTAMP_NTZ
  FROM VALUES
    ('HH-ZZ001', '900-12-3456', '1960-04-15', 'ZZ-ACCT-001', 'Test note one',   '{"name": "Test one"}',   900123456, '1960-04-15 08:00:00'),
    ('HH-ZZ002', '900-98-7654', '1955-09-30', 'ZZ-ACCT-002', 'Test note two',   '{"name": "Test two"}',   900987654, '1955-09-30 08:00:00'),
    ('HH-ZZ003', '900-55-1111', '1970-01-20', 'ZZ-ACCT-003', 'Test note three', '{"name": "Test three"}', 900551111, '1970-01-20 08:00:00');

CREATE SECURE VIEW WEALTH.GOLD.ZZ_TEST_CLIENTS AS
SELECT
  household_id,
  GOVERNANCE.POLICIES.MASK_TAX_ID(tax_id, household_id)                 AS tax_id,
  GOVERNANCE.POLICIES.MASK_DATE_OF_BIRTH(date_of_birth, household_id)   AS date_of_birth,
  GOVERNANCE.POLICIES.MASK_ACCOUNT_NUMBER(account_number, household_id) AS account_number,
  GOVERNANCE.POLICIES.MASK_UNREDACTED_TEXT(note, household_id)          AS note,
  raw_record,
  tax_id_number,
  born_at
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE
WHERE household_id IN (SELECT household_id FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS);

SELECT IFF(COUNT(*) = 3
           AND COUNT_IF(tax_id LIKE '900-%' AND note LIKE 'Test note%' AND raw_record IS NOT NULL
                        AND tax_id_number IS NOT NULL AND born_at IS NOT NULL) = 3,
  'PASS: transform reads every row of a gold table, unmasked',
  'FAIL: transform reads ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE;

SELECT IFF((SELECT COUNT(*) FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS) = 0
           AND (SELECT COUNT(*) FROM WEALTH.GOLD.ZZ_TEST_CLIENTS) = 0,
  'PASS: transform has no households, so MY_HOUSEHOLDS and the gold views return nothing to it',
  'FAIL: transform gets households from MY_HOUSEHOLDS or rows from the gold view') AS result;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM GOVERNANCE.ACCESS.USER_MAP;
  RETURN 'FAIL: transform read the mappings';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: transform cannot read the mappings (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading the mappings as transform failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

-- The comment is the one script 05 set, so nothing changes even if this is wrongly allowed.
EXECUTE IMMEDIATE $$
BEGIN
  ALTER ROW ACCESS POLICY GOVERNANCE.POLICIES.HOUSEHOLD_ROWS SET COMMENT =
    'Rows of households the user may see. Silver tables, the review queue, and gold through the schema tag.';
  RETURN 'FAIL: transform altered a row access policy';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: transform cannot change a row access policy (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: altering a row access policy as transform failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

-- Phase 1: you are mapped as an advisor.
USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 1
           AND MAX(household_id) = 'HH-ZZ001'
           AND MAX(tax_id) = '***-**-3456'
           AND MAX(date_of_birth) = '1960-04-15'
           AND MAX(account_number) = 'ZZ-ACCT-001'
           AND MAX(note) = '[WITHHELD]'
           AND COUNT_IF(raw_record IS NULL AND tax_id_number IS NULL AND born_at IS NULL) = 1,
  'PASS: an advisor sees their own household, the last four digits of the tax ID, no note, and no tagged column of another type',
  'FAIL: the advisor sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE;
  RETURN 'FAIL: an advisor read a gold _BASE table';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: an advisor cannot read a gold _BASE table (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading a gold _BASE table as an advisor failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

USE ROLE BRANCH_MANAGER;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 0,
  'PASS: the branch manager role sees nothing when your mapping says advisor',
  'FAIL: the branch manager role sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

-- A table granted by mistake: the schema tag's row policy and the column tags still hold.
-- The grants last through phase 2.
USE ROLE SYSADMIN;
GRANT SELECT ON TABLE WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE TO ROLE ADVISOR;
GRANT SELECT ON TABLE WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE TO ROLE BRANCH_MANAGER;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 1 AND MAX(tax_id) = '***-**-3456' AND MAX(note) = '[WITHHELD]'
           AND COUNT_IF(raw_record IS NULL AND tax_id_number IS NULL AND born_at IS NULL) = 1,
  'PASS: on a gold table granted by mistake, the advisor still sees one household, masked',
  'FAIL: on a gold table granted by mistake, the advisor sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE;

-- Phase 2: you are mapped as the manager of branch BR-ZZ.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, branch_id)
  SELECT CURRENT_USER(), 'branch_manager', 'BR-ZZ';

USE ROLE BRANCH_MANAGER;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 2
           AND COUNT_IF(household_id IN ('HH-ZZ001', 'HH-ZZ003')
                        AND tax_id = '[WITHHELD]' AND date_of_birth IS NULL
                        AND account_number = '[WITHHELD]' AND note = '[WITHHELD]') = 2,
  'PASS: a branch manager sees the branch''s households with every sensitive value withheld',
  'FAIL: the branch manager sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

-- Every column here is masked by a tag policy alone: text, date, JSON, number and timestamp.
SELECT IFF(COUNT(*) = 2
           AND COUNT_IF(tax_id = '[WITHHELD]' AND date_of_birth IS NULL AND account_number = '[WITHHELD]'
                        AND note = '[WITHHELD]' AND raw_record IS NULL AND tax_id_number IS NULL
                        AND born_at IS NULL) = 2,
  'PASS: on a gold table granted by mistake, a branch manager sees only the branch, with every tagged column masked',
  'FAIL: on a gold table granted by mistake, the branch manager sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 0,
  'PASS: the advisor role sees nothing when your mapping says branch manager',
  'FAIL: the advisor role sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

USE ROLE SYSADMIN;
REVOKE SELECT ON TABLE WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE FROM ROLE ADVISOR;
REVOKE SELECT ON TABLE WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE FROM ROLE BRANCH_MANAGER;

-- Phase 3: you are mapped as both advisor ADV-ZZTEST and manager of branch BR-ZZ, and you
-- use a role that holds both business roles, as a producing branch manager would. You see
-- the whole branch, but advisor-level values only for your own client, HH-ZZ001.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type, advisor_id)
  SELECT CURRENT_USER(), 'advisor', 'ADV-ZZTEST';

USE ROLE SYSADMIN;
CREATE ROLE ZZ_TEST_PRODUCING_BM COMMENT = 'Step 1 test only: an advisor who is also a branch manager';
GRANT ROLE ADVISOR        TO ROLE ZZ_TEST_PRODUCING_BM;
GRANT ROLE BRANCH_MANAGER TO ROLE ZZ_TEST_PRODUCING_BM;
GRANT ROLE ZZ_TEST_PRODUCING_BM TO ROLE SYSADMIN;

USE ROLE ZZ_TEST_PRODUCING_BM;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 2
           AND COUNT_IF(household_id = 'HH-ZZ001' AND tax_id = '***-**-3456'
                        AND date_of_birth = '1960-04-15' AND account_number = 'ZZ-ACCT-001') = 1
           AND COUNT_IF(household_id = 'HH-ZZ003' AND tax_id = '[WITHHELD]'
                        AND date_of_birth IS NULL AND account_number = '[WITHHELD]') = 1,
  'PASS: someone who is both advisor and branch manager sees advisor-level values for their own client only',
  'FAIL: the advisor and branch manager sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

USE ROLE SYSADMIN;
DROP ROLE ZZ_TEST_PRODUCING_BM;

-- Phase 4: you are mapped as compliance.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type)
  SELECT CURRENT_USER(), 'compliance';

USE ROLE COMPLIANCE_OFFICER;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 3
           AND COUNT_IF(tax_id LIKE '900-%' AND date_of_birth IS NOT NULL
                        AND account_number LIKE 'ZZ-ACCT-%' AND note LIKE 'Test note%') = 3,
  'PASS: compliance sees every household, unmasked',
  'FAIL: compliance sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

SELECT IFF(COUNT(*) = 3
           AND COUNT_IF(raw_record IS NULL AND tax_id_number IS NULL AND born_at IS NULL) = 3,
  'PASS: compliance doesn''t see raw records or PII in columns of unexpected types, which fail closed',
  'FAIL: compliance sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM GOVERNANCE.AUDIT.ROLE_CONFLICTS;
  IF (n = 0) THEN
    RETURN 'PASS: compliance can read ROLE_CONFLICTS, and no user holds two conflicting roles';
  END IF;
  RETURN 'FAIL: ROLE_CONFLICTS lists ' || n || ' users with conflicting roles';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: compliance cannot read ROLE_CONFLICTS: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

USE ROLE BRANCH_MANAGER;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 0,
  'PASS: the branch manager role sees nothing when your mapping says compliance',
  'FAIL: the branch manager role sees ' || ARRAY_AGG(OBJECT_CONSTRUCT(*))::VARCHAR) AS result
FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;

------------------------------------------------------------------------------------------
-- AML: a test flags table in silver and its view in AML
------------------------------------------------------------------------------------------
-- Phase 5: you are mapped as the AML officer.
USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
INSERT INTO GOVERNANCE.ACCESS.USER_MAP (snowflake_user, person_type)
  SELECT CURRENT_USER(), 'aml_officer';

USE ROLE TRANSFORM_SERVICE;
USE WAREHOUSE TRANSFORM_WH;

CREATE TABLE WEALTH.SILVER.ZZ_TEST_FLAGS (flag_id VARCHAR, household_id VARCHAR, reason VARCHAR)
  WITH ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY ON (flag_id);
INSERT INTO WEALTH.SILVER.ZZ_TEST_FLAGS VALUES ('FL-ZZ001', 'HH-ZZ001', 'Test flag');
CREATE SECURE VIEW WEALTH.AML.ZZ_TEST_FLAGS AS
  SELECT flag_id, household_id, reason FROM WEALTH.SILVER.ZZ_TEST_FLAGS;

SELECT IFF(COUNT(*) = 1, 'PASS: transform reads the flags it builds',
  'FAIL: transform reads ' || COUNT(*) || ' flags, expected 1') AS result
FROM WEALTH.SILVER.ZZ_TEST_FLAGS;

USE ROLE AML_OFFICER;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 1, 'PASS: the AML officer reads flags through the AML views',
  'FAIL: the AML officer reads ' || COUNT(*) || ' flags, expected 1') AS result
FROM WEALTH.AML.ZZ_TEST_FLAGS;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM WEALTH.GOLD.ZZ_TEST_CLIENTS;
  RETURN 'FAIL: the AML officer read a gold view';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: the AML officer has no access to gold (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading gold as the AML officer failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

-- Without CORTEX_USER, Snowflake doesn't resolve AI functions at all, so the call fails as
-- "Unknown function" (error 2139). A misspelled name fails the same way, so this check alone
-- accepts 2139, and the advisor check below makes the identical call, which must succeed.
EXECUTE IMMEDIATE $$
DECLARE
  reply VARCHAR;
BEGIN
  SELECT AI_COMPLETE('llama3.1-8b', 'Reply with the word OK.') INTO :reply;
  RETURN 'FAIL: the AML officer called an AI function';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 2139)),
      'PASS: the AML officer cannot call AI functions (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: calling an AI function as the AML officer failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

USE ROLE COMPLIANCE_OFFICER;
USE WAREHOUSE APP_WH;

EXECUTE IMMEDIATE $$
DECLARE
  n INTEGER;
BEGIN
  SELECT COUNT(*) INTO :n FROM WEALTH.AML.ZZ_TEST_FLAGS;
  RETURN 'FAIL: compliance read the flags';
EXCEPTION
  WHEN OTHER THEN
    RETURN IFF((SQLSTATE = '42501' OR SQLCODE IN (2003, 391707)),
      'PASS: compliance cannot read the flags (' || REPLACE(SQLERRM, '\n', ' ') || ')',
      'FAIL: reading the flags as compliance failed, but not with an access error: ' || SQLCODE || ' (' || SQLSTATE || ') ' || REPLACE(SQLERRM, '\n', ' '));
END;
$$;

-- A flags view granted by mistake: the row policy still hides every flag.
USE ROLE SYSADMIN;
GRANT USAGE ON SCHEMA WEALTH.AML TO ROLE ADVISOR;
GRANT SELECT ON VIEW WEALTH.AML.ZZ_TEST_FLAGS TO ROLE ADVISOR;

USE ROLE ADVISOR;
USE WAREHOUSE APP_WH;

SELECT IFF(COUNT(*) = 0,
  'PASS: on a flags view granted by mistake, an advisor sees no flags',
  'FAIL: on a flags view granted by mistake, an advisor sees ' || COUNT(*) || ' flags') AS result
FROM WEALTH.AML.ZZ_TEST_FLAGS;

-- The same AI call the AML officer was refused. If it succeeds here, the refusal above came
-- from the missing grant, not a misspelled function or a missing model. One short reply costs
-- a tiny fraction of a credit.
EXECUTE IMMEDIATE $$
DECLARE
  reply VARCHAR;
BEGIN
  SELECT AI_COMPLETE('llama3.1-8b', 'Reply with the word OK.') INTO :reply;
  RETURN 'PASS: an advisor can call AI functions';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: an advisor cannot call AI functions: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

USE ROLE SYSADMIN;
REVOKE SELECT ON VIEW WEALTH.AML.ZZ_TEST_FLAGS FROM ROLE ADVISOR;
REVOKE USAGE ON SCHEMA WEALTH.AML FROM ROLE ADVISOR;

------------------------------------------------------------------------------------------
-- Service roles in AI and APP (scripts 06 and 07)
------------------------------------------------------------------------------------------
USE ROLE DRAFTING_SERVICE;
USE WAREHOUSE AI_WH;

-- Created suspended, so it never runs.
EXECUTE IMMEDIATE $$
BEGIN
  CREATE TASK WEALTH.APP.ZZ_TEST_TASK WAREHOUSE = AI_WH SCHEDULE = '60 MINUTE' AS SELECT 1;
  RETURN 'PASS: the drafting service can create tasks in APP';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'FAIL: the drafting service cannot create tasks in APP: ' || REPLACE(SQLERRM, '\n', ' ');
END;
$$;

USE ROLE ACCOUNTADMIN;
USE WAREHOUSE ADMIN_WH;

SHOW GRANTS TO ROLE SEARCH_OWNER;
SELECT IFF(COUNT(*) = 1,
  'PASS: the search owner can create Cortex Search services in AI',
  'FAIL: the search owner cannot create Cortex Search services in AI') AS result
FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
WHERE "privilege" = 'CREATE CORTEX SEARCH SERVICE' AND "name" = 'WEALTH.AI';

------------------------------------------------------------------------------------------
-- Clean up
------------------------------------------------------------------------------------------
USE ROLE SYSADMIN;
USE WAREHOUSE ADMIN_WH;
DROP VIEW  IF EXISTS WEALTH.GOLD.ZZ_TEST_CLIENTS;
DROP TABLE IF EXISTS WEALTH.GOLD.ZZ_TEST_CLIENTS_BASE;
DROP VIEW  IF EXISTS WEALTH.AML.ZZ_TEST_FLAGS;
DROP TABLE IF EXISTS WEALTH.SILVER.ZZ_TEST_FLAGS;
DROP TABLE IF EXISTS WEALTH.BRONZE.ZZ_TEST_EVENTS;
DROP TASK  IF EXISTS WEALTH.APP.ZZ_TEST_TASK;
DROP ROLE  IF EXISTS ZZ_TEST_PRODUCING_BM;
REMOVE @WEALTH.LANDING.BATCH_STAGE/zz_test/;
REMOVE @WEALTH.LANDING.DOCS_STAGE/zz_test/;
REVOKE USAGE ON SCHEMA WEALTH.AML FROM ROLE ADVISOR;

USE ROLE SECURITYADMIN;
USE WAREHOUSE ADMIN_WH;
DROP TAG IF EXISTS GOVERNANCE.TAGS.ZZ_TEST_TAG;
DELETE FROM GOVERNANCE.ACCESS.USER_MAP WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER());
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD WHERE advisor_id LIKE 'ADV-ZZTEST%';
DELETE FROM GOVERNANCE.ACCESS.ADVISOR_BRANCH WHERE advisor_id LIKE 'ADV-ZZTEST%';

USE ROLE SYSADMIN;
SELECT 'Step 1 test finished. Every check above should read PASS.' AS result;
