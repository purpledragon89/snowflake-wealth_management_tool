-- Step 1, script 06: the access table in README, Roles.
-- Run as SYSADMIN, after 05. Safe to rerun.
-- SYSADMIN owns every WEALTH schema, so it makes every grant, including in the managed-access
-- schemas. Where objects don't exist yet, it grants on future objects of that type, and on
-- all existing ones too, so a rerun covers anything created in between.
-- Object grants that name objects built later (NOTES, the drafting input view, the review
-- queue, the search services) come with the steps that build them.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

-- Every custom role that touches WEALTH
GRANT USAGE ON DATABASE WEALTH TO ROLE INGEST_SERVICE;
GRANT USAGE ON DATABASE WEALTH TO ROLE TRANSFORM_SERVICE;
GRANT USAGE ON DATABASE WEALTH TO ROLE SEARCH_OWNER;
GRANT USAGE ON DATABASE WEALTH TO ROLE DRAFTING_SERVICE;
GRANT USAGE ON DATABASE WEALTH TO ROLE REVIEW_APP;
GRANT USAGE ON DATABASE WEALTH TO ROLE ADVISOR;
GRANT USAGE ON DATABASE WEALTH TO ROLE BRANCH_MANAGER;
GRANT USAGE ON DATABASE WEALTH TO ROLE COMPLIANCE_OFFICER;
GRANT USAGE ON DATABASE WEALTH TO ROLE AML_OFFICER;

------------------------------------------------------------------------------------------
-- LANDING: the ingest service uploads to both stages; dbt reads the documents stage.
-- Business roles get nothing: staged files hold raw PII that masking can't reach.
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.LANDING TO ROLE INGEST_SERVICE;
GRANT READ, WRITE ON STAGE WEALTH.LANDING.BATCH_STAGE TO ROLE INGEST_SERVICE;
GRANT READ, WRITE ON STAGE WEALTH.LANDING.DOCS_STAGE  TO ROLE INGEST_SERVICE;
GRANT USAGE ON FILE FORMAT WEALTH.LANDING.CSV_WITH_HEADER TO ROLE INGEST_SERVICE;
GRANT USAGE ON FILE FORMAT WEALTH.LANDING.JSON_LINES      TO ROLE INGEST_SERVICE;

GRANT USAGE ON SCHEMA WEALTH.LANDING TO ROLE TRANSFORM_SERVICE;
GRANT READ ON STAGE WEALTH.LANDING.DOCS_STAGE TO ROLE TRANSFORM_SERVICE;

------------------------------------------------------------------------------------------
-- BRONZE: append-only by grant. Ingest only inserts; transform only reads. Neither can
-- update, delete or truncate. SYSADMIN creates the bronze tables in the data step.
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.BRONZE TO ROLE INGEST_SERVICE;
GRANT INSERT ON FUTURE TABLES IN SCHEMA WEALTH.BRONZE TO ROLE INGEST_SERVICE;
GRANT INSERT ON ALL TABLES    IN SCHEMA WEALTH.BRONZE TO ROLE INGEST_SERVICE;

GRANT USAGE ON SCHEMA WEALTH.BRONZE TO ROLE TRANSFORM_SERVICE;
GRANT SELECT ON FUTURE TABLES IN SCHEMA WEALTH.BRONZE TO ROLE TRANSFORM_SERVICE;
GRANT SELECT ON ALL TABLES    IN SCHEMA WEALTH.BRONZE TO ROLE TRANSFORM_SERVICE;

------------------------------------------------------------------------------------------
-- SILVER, GOLD, AML and AI: built by the transform service
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.SILVER TO ROLE TRANSFORM_SERVICE;
GRANT CREATE TABLE, CREATE VIEW, CREATE DYNAMIC TABLE ON SCHEMA WEALTH.SILVER TO ROLE TRANSFORM_SERVICE;

GRANT USAGE ON SCHEMA WEALTH.GOLD TO ROLE TRANSFORM_SERVICE;
GRANT CREATE TABLE, CREATE VIEW, CREATE DYNAMIC TABLE ON SCHEMA WEALTH.GOLD TO ROLE TRANSFORM_SERVICE;

GRANT USAGE ON SCHEMA WEALTH.AML TO ROLE TRANSFORM_SERVICE;
GRANT CREATE VIEW ON SCHEMA WEALTH.AML TO ROLE TRANSFORM_SERVICE;

GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE TRANSFORM_SERVICE;
GRANT CREATE TABLE, CREATE VIEW, CREATE DYNAMIC TABLE ON SCHEMA WEALTH.AI TO ROLE TRANSFORM_SERVICE;

------------------------------------------------------------------------------------------
-- GOLD for people: views only. A future grant on views never covers a _BASE table.
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.GOLD TO ROLE ADVISOR;
GRANT USAGE ON SCHEMA WEALTH.GOLD TO ROLE BRANCH_MANAGER;
GRANT USAGE ON SCHEMA WEALTH.GOLD TO ROLE COMPLIANCE_OFFICER;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA WEALTH.GOLD TO ROLE ADVISOR;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA WEALTH.GOLD TO ROLE BRANCH_MANAGER;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA WEALTH.GOLD TO ROLE COMPLIANCE_OFFICER;
GRANT SELECT ON ALL VIEWS    IN SCHEMA WEALTH.GOLD TO ROLE ADVISOR;
GRANT SELECT ON ALL VIEWS    IN SCHEMA WEALTH.GOLD TO ROLE BRANCH_MANAGER;
GRANT SELECT ON ALL VIEWS    IN SCHEMA WEALTH.GOLD TO ROLE COMPLIANCE_OFFICER;

------------------------------------------------------------------------------------------
-- AML: the AML officer only. No other business role can see these views exist.
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.AML TO ROLE AML_OFFICER;
GRANT SELECT ON FUTURE VIEWS IN SCHEMA WEALTH.AML TO ROLE AML_OFFICER;
GRANT SELECT ON ALL VIEWS    IN SCHEMA WEALTH.AML TO ROLE AML_OFFICER;

------------------------------------------------------------------------------------------
-- AI: search services, the semantic view and the agent. Object grants come with the AI layer.
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.SILVER TO ROLE SEARCH_OWNER;
GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE SEARCH_OWNER;
GRANT CREATE CORTEX SEARCH SERVICE ON SCHEMA WEALTH.AI TO ROLE SEARCH_OWNER;
GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE DRAFTING_SERVICE;
GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE ADVISOR;
GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE BRANCH_MANAGER;
GRANT USAGE ON SCHEMA WEALTH.AI TO ROLE COMPLIANCE_OFFICER;

------------------------------------------------------------------------------------------
-- APP: drafting owns its task and stream; the review app role owns the app, which
-- SYSADMIN creates and hands over in the app step. Advisors and branch managers open it.
------------------------------------------------------------------------------------------
GRANT USAGE ON SCHEMA WEALTH.APP TO ROLE DRAFTING_SERVICE;
GRANT CREATE TASK, CREATE STREAM ON SCHEMA WEALTH.APP TO ROLE DRAFTING_SERVICE;
GRANT USAGE ON SCHEMA WEALTH.APP TO ROLE REVIEW_APP;
GRANT USAGE ON SCHEMA WEALTH.APP TO ROLE ADVISOR;
GRANT USAGE ON SCHEMA WEALTH.APP TO ROLE BRANCH_MANAGER;
-- dbt reads approved outreach from the review queue into CLIENT_PASSAGES, for search.
-- SELECT on the queue comes with the app step, which creates it.
GRANT USAGE ON SCHEMA WEALTH.APP TO ROLE TRANSFORM_SERVICE;

------------------------------------------------------------------------------------------
-- Cost attribution: which workload each warehouse serves
------------------------------------------------------------------------------------------
ALTER WAREHOUSE ADMIN_WH     SET TAG GOVERNANCE.TAGS.COST_CENTER = 'admin';
ALTER WAREHOUSE INGEST_WH    SET TAG GOVERNANCE.TAGS.COST_CENTER = 'ingest';
ALTER WAREHOUSE TRANSFORM_WH SET TAG GOVERNANCE.TAGS.COST_CENTER = 'transform';
ALTER WAREHOUSE AI_WH        SET TAG GOVERNANCE.TAGS.COST_CENTER = 'ai';
ALTER WAREHOUSE APP_WH       SET TAG GOVERNANCE.TAGS.COST_CENTER = 'app';
