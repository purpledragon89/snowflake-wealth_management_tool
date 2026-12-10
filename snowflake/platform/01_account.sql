-- Step 1, script 01: account settings that only ACCOUNTADMIN can make.
-- Run as ACCOUNTADMIN, once, before the other step 1 scripts. Safe to rerun.
-- See README: Roles, "Who creates what".

USE ROLE ACCOUNTADMIN;
USE SECONDARY ROLES NONE;

-- Cortex may process prompts in another AWS US region, never outside the US.
ALTER ACCOUNT SET CORTEX_ENABLED_CROSS_REGION = 'AWS_US';

-- Show times in US Mountain Time, the time zone silver stores.
ALTER ACCOUNT SET TIMEZONE = 'America/Denver';

-- No role gets AI features by default: PUBLIC holds CORTEX_USER and COPILOT_USER in a new
-- account, and both come off. Script 07 grants CORTEX_USER to the roles that use AI features.
-- Each revoke runs only if PUBLIC still holds the role, so a rerun skips it, and any error
-- stops the run instead of being mistaken for "already revoked".
EXECUTE IMMEDIATE $$
DECLARE
  held INTEGER;
BEGIN
  SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.CORTEX_USER;
  SELECT COUNT_IF("grantee_name" = 'PUBLIC') INTO :held FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (held = 0) THEN
    RETURN 'Skipped: PUBLIC no longer holds CORTEX_USER';
  END IF;
  REVOKE DATABASE ROLE SNOWFLAKE.CORTEX_USER FROM ROLE PUBLIC;
  RETURN 'Revoked CORTEX_USER from PUBLIC';
END;
$$;

-- COPILOT_USER may not exist in every account, so check for it first.
EXECUTE IMMEDIATE $$
DECLARE
  found INTEGER;
  held INTEGER;
BEGIN
  SHOW DATABASE ROLES LIKE 'COPILOT_USER' IN DATABASE SNOWFLAKE;
  SELECT COUNT(*) INTO :found FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (found = 0) THEN
    RETURN 'Skipped: this account has no COPILOT_USER role';
  END IF;
  SHOW GRANTS OF DATABASE ROLE SNOWFLAKE.COPILOT_USER;
  SELECT COUNT_IF("grantee_name" = 'PUBLIC') INTO :held FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()));
  IF (held = 0) THEN
    RETURN 'Skipped: PUBLIC no longer holds COPILOT_USER';
  END IF;
  REVOKE DATABASE ROLE SNOWFLAKE.COPILOT_USER FROM ROLE PUBLIC;
  RETURN 'Revoked COPILOT_USER from PUBLIC';
END;
$$;

-- SYSADMIN creates every role and user, then grants from there (for the sake of project setup).
GRANT CREATE ROLE ON ACCOUNT TO ROLE SYSADMIN;
GRANT CREATE USER ON ACCOUNT TO ROLE SYSADMIN;

-- The free Marketplace listings are added once, as ACCOUNTADMIN, which then grants access to
-- the roles that read them. So SYSADMIN doesn't need IMPORT SHARE, and this takes it back if
-- it holds it. Revoking a privilege a role doesn't hold changes nothing.
REVOKE IMPORT SHARE ON ACCOUNT FROM ROLE SYSADMIN;

-- SECURITYADMIN owns GOVERNANCE. It attaches policies to tags and sets the HOUSEHOLD_ROWS tag
-- on the GOLD schema, and it reads account usage for the audit views.
GRANT APPLY TAG ON ACCOUNT TO ROLE SECURITYADMIN;
GRANT APPLY MASKING POLICY ON ACCOUNT TO ROLE SECURITYADMIN;
GRANT APPLY ROW ACCESS POLICY ON ACCOUNT TO ROLE SECURITYADMIN;
GRANT DATABASE ROLE SNOWFLAKE.GOVERNANCE_VIEWER TO ROLE SECURITYADMIN;  -- access and query history
GRANT DATABASE ROLE SNOWFLAKE.SECURITY_VIEWER TO ROLE SECURITYADMIN;    -- grants to users

-- Your own login: SYSADMIN by default, and no secondary roles, so switching roles
-- really changes what a session can do. ADMIN_WH is created in script 03.
-- The name is quoted so that IDENTIFIER() accepts any login name, such as an email address.
SET admin_user = '"' || CURRENT_USER() || '"';
ALTER USER IDENTIFIER($admin_user) SET
  DEFAULT_ROLE = SYSADMIN
  DEFAULT_WAREHOUSE = ADMIN_WH
  DEFAULT_SECONDARY_ROLES = ();
