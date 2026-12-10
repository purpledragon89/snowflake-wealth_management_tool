-- Step 1, script 02: roles and users.
-- Run as SYSADMIN, after 01. Safe to rerun.
-- Variables (snowflake/run_step1.sh passes them): ingest_key, transform_key, search_key, drafting_key,
-- each a service user's RSA public key without its header and footer lines.
-- See README: Roles.

USE ROLE SYSADMIN;
USE SECONDARY ROLES NONE;

-- Business roles
CREATE ROLE IF NOT EXISTS ADVISOR            COMMENT = 'Financial advisor: their own households';
CREATE ROLE IF NOT EXISTS BRANCH_MANAGER     COMMENT = 'Branch manager: every household in their branch; approves outreach';
CREATE ROLE IF NOT EXISTS COMPLIANCE_OFFICER COMMENT = 'Compliance: every household, unmasked, read-only. No flags.';
CREATE ROLE IF NOT EXISTS AML_OFFICER        COMMENT = 'AML officer: suspicious-activity flags, never through an agent';

-- Service roles
CREATE ROLE IF NOT EXISTS INGEST_SERVICE     COMMENT = 'Prefect loads and the streaming producer: write landing, insert bronze';
CREATE ROLE IF NOT EXISTS TRANSFORM_SERVICE  COMMENT = 'dbt: reads bronze, builds silver, gold, AML and AI, unmasked';
CREATE ROLE IF NOT EXISTS SEARCH_OWNER       COMMENT = 'Owns the Cortex Search services';
CREATE ROLE IF NOT EXISTS DRAFTING_SERVICE   COMMENT = 'Owns the task that drafts outreach when an alert fires';
CREATE ROLE IF NOT EXISTS REVIEW_APP         COMMENT = 'Owns the review-queue Streamlit app. No user signs in with it.';

-- Every custom role rolls up to SYSADMIN, for the sake of project setup. Because the policies
-- count inherited roles, SYSADMIN sees every row and value unmasked (README: Roles).
GRANT ROLE ADVISOR            TO ROLE SYSADMIN;
GRANT ROLE BRANCH_MANAGER     TO ROLE SYSADMIN;
GRANT ROLE COMPLIANCE_OFFICER TO ROLE SYSADMIN;
GRANT ROLE AML_OFFICER        TO ROLE SYSADMIN;
GRANT ROLE INGEST_SERVICE     TO ROLE SYSADMIN;
GRANT ROLE TRANSFORM_SERVICE  TO ROLE SYSADMIN;
GRANT ROLE SEARCH_OWNER       TO ROLE SYSADMIN;
GRANT ROLE DRAFTING_SERVICE   TO ROLE SYSADMIN;
GRANT ROLE REVIEW_APP         TO ROLE SYSADMIN;

-- Users: CREATE adds a missing user, and ALTER puts every setting back to what is written
-- here, so a rerun applies any edit.

-- Service users: key pair only, no password, one role each. The query tag names the
-- service, so its queries can be traced in the usage views.
CREATE USER IF NOT EXISTS SVC_INGEST TYPE = SERVICE;
ALTER USER SVC_INGEST SET
  TYPE = SERVICE
  DEFAULT_ROLE = INGEST_SERVICE
  DEFAULT_WAREHOUSE = INGEST_WH
  DEFAULT_SECONDARY_ROLES = ()
  RSA_PUBLIC_KEY = '<% ingest_key %>'
  QUERY_TAG = 'wealth:ingest'
  COMMENT = 'Prefect load flows and the streaming producer';
GRANT ROLE INGEST_SERVICE TO USER SVC_INGEST;

CREATE USER IF NOT EXISTS SVC_TRANSFORM TYPE = SERVICE;
ALTER USER SVC_TRANSFORM SET
  TYPE = SERVICE
  DEFAULT_ROLE = TRANSFORM_SERVICE
  DEFAULT_WAREHOUSE = TRANSFORM_WH
  DEFAULT_SECONDARY_ROLES = ()
  RSA_PUBLIC_KEY = '<% transform_key %>'
  QUERY_TAG = 'wealth:transform'
  COMMENT = 'dbt, run by Prefect';
GRANT ROLE TRANSFORM_SERVICE TO USER SVC_TRANSFORM;

CREATE USER IF NOT EXISTS SVC_SEARCH TYPE = SERVICE;
ALTER USER SVC_SEARCH SET
  TYPE = SERVICE
  DEFAULT_ROLE = SEARCH_OWNER
  DEFAULT_WAREHOUSE = AI_WH
  DEFAULT_SECONDARY_ROLES = ()
  RSA_PUBLIC_KEY = '<% search_key %>'
  QUERY_TAG = 'wealth:search'
  COMMENT = 'Deploys the Cortex Search services';
GRANT ROLE SEARCH_OWNER TO USER SVC_SEARCH;

CREATE USER IF NOT EXISTS SVC_DRAFTING TYPE = SERVICE;
ALTER USER SVC_DRAFTING SET
  TYPE = SERVICE
  DEFAULT_ROLE = DRAFTING_SERVICE
  DEFAULT_WAREHOUSE = AI_WH
  DEFAULT_SECONDARY_ROLES = ()
  RSA_PUBLIC_KEY = '<% drafting_key %>'
  QUERY_TAG = 'wealth:drafting'
  COMMENT = 'Deploys the drafting task';
GRANT ROLE DRAFTING_SERVICE TO USER SVC_DRAFTING;

-- Demo users: one role each, which is also the default role, because the agent runs with
-- the default role. No password yet: one is set, with MFA, before the first demo.
CREATE USER IF NOT EXISTS DEMO_ADVISOR_A TYPE = PERSON;
ALTER USER DEMO_ADVISOR_A SET
  TYPE = PERSON
  DEFAULT_ROLE = ADVISOR
  DEFAULT_WAREHOUSE = APP_WH
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'Demo: Advisor A, branch BR-01';
GRANT ROLE ADVISOR TO USER DEMO_ADVISOR_A;

CREATE USER IF NOT EXISTS DEMO_ADVISOR_B TYPE = PERSON;
ALTER USER DEMO_ADVISOR_B SET
  TYPE = PERSON
  DEFAULT_ROLE = ADVISOR
  DEFAULT_WAREHOUSE = APP_WH
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'Demo: Advisor B, branch BR-01';
GRANT ROLE ADVISOR TO USER DEMO_ADVISOR_B;

CREATE USER IF NOT EXISTS DEMO_BRANCH_MANAGER TYPE = PERSON;
ALTER USER DEMO_BRANCH_MANAGER SET
  TYPE = PERSON
  DEFAULT_ROLE = BRANCH_MANAGER
  DEFAULT_WAREHOUSE = APP_WH
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'Demo: branch manager of BR-01';
GRANT ROLE BRANCH_MANAGER TO USER DEMO_BRANCH_MANAGER;

CREATE USER IF NOT EXISTS DEMO_COMPLIANCE TYPE = PERSON;
ALTER USER DEMO_COMPLIANCE SET
  TYPE = PERSON
  DEFAULT_ROLE = COMPLIANCE_OFFICER
  DEFAULT_WAREHOUSE = APP_WH
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'Demo: compliance officer';
GRANT ROLE COMPLIANCE_OFFICER TO USER DEMO_COMPLIANCE;

CREATE USER IF NOT EXISTS DEMO_AML_OFFICER TYPE = PERSON;
ALTER USER DEMO_AML_OFFICER SET
  TYPE = PERSON
  DEFAULT_ROLE = AML_OFFICER
  DEFAULT_WAREHOUSE = APP_WH
  DEFAULT_SECONDARY_ROLES = ()
  COMMENT = 'Demo: AML officer';
GRANT ROLE AML_OFFICER TO USER DEMO_AML_OFFICER;
