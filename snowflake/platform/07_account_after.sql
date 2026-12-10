-- Step 1, script 07: account-level grants and cost guardrails that need the roles and
-- warehouses to exist, and that only ACCOUNTADMIN can make.
-- Run as ACCOUNTADMIN, after 06. Safe to rerun.
-- Variable (snowflake/run_step1.sh passes it): admin_email, a verified email address of a user
-- in this account, for budget alerts.

USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

-- AI features only for the roles that call them. The AML officer gets none.
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE TRANSFORM_SERVICE;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE SEARCH_OWNER;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE DRAFTING_SERVICE;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE ADVISOR;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE BRANCH_MANAGER;
GRANT DATABASE ROLE SNOWFLAKE.CORTEX_USER TO ROLE COMPLIANCE_OFFICER;

-- The review app runs with its owner's rights. READ SESSION lets row access policies see the
-- viewer through CURRENT_USER() (README: Why Cortex, Streamlit review queue).
GRANT READ SESSION ON ACCOUNT TO ROLE REVIEW_APP;

-- The drafting service owns and runs the drafting task.
GRANT EXECUTE TASK ON ACCOUNT TO ROLE DRAFTING_SERVICE;

------------------------------------------------------------------------------------------
-- Resource monitors: 48 credits a month across the five warehouses, out of the trial's
-- $400 (about 133 credits at $3 a credit). Each one emails account admins at 75%, stops new
-- queries at 100%, and cancels running ones at 110%.
-- CREATE sets the monthly cycle once; ALTER keeps quotas and triggers in line on a rerun.
------------------------------------------------------------------------------------------
CREATE RESOURCE MONITOR IF NOT EXISTS TRANSFORM_WH_MONITOR WITH CREDIT_QUOTA = 20 FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS AI_WH_MONITOR        WITH CREDIT_QUOTA = 10 FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS APP_WH_MONITOR       WITH CREDIT_QUOTA = 8  FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS INGEST_WH_MONITOR    WITH CREDIT_QUOTA = 5  FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;
CREATE RESOURCE MONITOR IF NOT EXISTS ADMIN_WH_MONITOR     WITH CREDIT_QUOTA = 5  FREQUENCY = MONTHLY START_TIMESTAMP = IMMEDIATELY;

ALTER RESOURCE MONITOR TRANSFORM_WH_MONITOR SET CREDIT_QUOTA = 20
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR AI_WH_MONITOR SET CREDIT_QUOTA = 10
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR APP_WH_MONITOR SET CREDIT_QUOTA = 8
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR INGEST_WH_MONITOR SET CREDIT_QUOTA = 5
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;
ALTER RESOURCE MONITOR ADMIN_WH_MONITOR SET CREDIT_QUOTA = 5
  TRIGGERS ON 75 PERCENT DO NOTIFY ON 100 PERCENT DO SUSPEND ON 110 PERCENT DO SUSPEND_IMMEDIATE;

ALTER WAREHOUSE TRANSFORM_WH SET RESOURCE_MONITOR = TRANSFORM_WH_MONITOR;
ALTER WAREHOUSE AI_WH        SET RESOURCE_MONITOR = AI_WH_MONITOR;
ALTER WAREHOUSE APP_WH       SET RESOURCE_MONITOR = APP_WH_MONITOR;
ALTER WAREHOUSE INGEST_WH    SET RESOURCE_MONITOR = INGEST_WH_MONITOR;
ALTER WAREHOUSE ADMIN_WH     SET RESOURCE_MONITOR = ADMIN_WH_MONITOR;

------------------------------------------------------------------------------------------
-- Account budget: covers what resource monitors can't, such as Snowpipe Streaming,
-- serverless tasks and Cortex. 100 credits a month. A budget warns; it never stops anything.
------------------------------------------------------------------------------------------
-- Activating an active budget fails with BUDGET_ALREADY_ACTIVATED, which a rerun expects.
-- Any other error stops the run.
EXECUTE IMMEDIATE $$
BEGIN
  CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!ACTIVATE();
  RETURN 'Activated the account budget';
EXCEPTION
  WHEN OTHER THEN
    IF (CONTAINS(SQLERRM, 'BUDGET_ALREADY_ACTIVATED')) THEN
      RETURN 'Skipped: the account budget was already active';
    END IF;
    RAISE;
END;
$$;

CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!SET_SPENDING_LIMIT(100);

-- Budget emails go only to verified addresses of users in the account. If they can't be
-- set, the rest of step 1 still works, so the block reports a WARN with the error instead
-- of stopping, and snowflake/run_step1.sh lists it at the end.
EXECUTE IMMEDIATE $$
BEGIN
  CALL SNOWFLAKE.LOCAL.ACCOUNT_ROOT_BUDGET!SET_EMAIL_NOTIFICATIONS('<% admin_email %>');
  RETURN 'Budget alerts go to <% admin_email %>';
EXCEPTION
  WHEN OTHER THEN
    RETURN 'WARN: budget alerts are not set, so nothing will warn you about serverless or AI spend. '
      || 'If <% admin_email %> is not verified, verify it in Snowsight and rerun 07. '
      || 'Error ' || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM;
END;
$$;
