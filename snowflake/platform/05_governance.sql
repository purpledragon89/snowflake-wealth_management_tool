-- Step 1, script 05: governance objects.
-- Run as SECURITYADMIN, after 04. Safe to rerun: a rerun puts every function, view and
-- policy body back to what is written here.
-- See README: Governance.
--
-- Role checks use IS_ROLE_IN_SESSION(), which counts inherited roles, so a person with a
-- composite role gets what each part allows. Because every custom role rolls up to SYSADMIN,
-- SYSADMIN passes every check (README: Roles).

USE ROLE SECURITYADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

-- Take over GOVERNANCE from SYSADMIN, which created it in script 04.
GRANT OWNERSHIP ON DATABASE GOVERNANCE TO ROLE SECURITYADMIN COPY CURRENT GRANTS;
GRANT OWNERSHIP ON ALL SCHEMAS IN DATABASE GOVERNANCE TO ROLE SECURITYADMIN COPY CURRENT GRANTS;
DROP SCHEMA IF EXISTS GOVERNANCE.PUBLIC;

CREATE SCHEMA IF NOT EXISTS GOVERNANCE.TAGS     WITH MANAGED ACCESS COMMENT = 'PII, HOUSEHOLD_ROWS and COST_CENTER tags';
CREATE SCHEMA IF NOT EXISTS GOVERNANCE.POLICIES WITH MANAGED ACCESS COMMENT = 'Masking functions, masking policies and row access policies';
CREATE SCHEMA IF NOT EXISTS GOVERNANCE.ACCESS   WITH MANAGED ACCESS COMMENT = 'Access mappings, their stage, and MY_HOUSEHOLDS';
CREATE SCHEMA IF NOT EXISTS GOVERNANCE.AUDIT    WITH MANAGED ACCESS COMMENT = 'Audit views for compliance';

------------------------------------------------------------------------------------------
-- Tags
-- CREATE ... IF NOT EXISTS leaves an existing tag alone. To allow a new value later, use
-- ALTER TAG ... ADD ALLOWED_VALUES.
------------------------------------------------------------------------------------------

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.PII
  ALLOWED_VALUES 'TAX_ID', 'DATE_OF_BIRTH', 'ACCOUNT_NUMBER', 'UNREDACTED_TEXT', 'RAW_RECORD'
  COMMENT = 'What a sensitive column holds. The value picks the mask.';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.HOUSEHOLD_ROWS
  COMMENT = 'Set on the GOLD schema. Applies the HOUSEHOLD_ROWS policy to every table with a household_id column.';

CREATE TAG IF NOT EXISTS GOVERNANCE.TAGS.COST_CENTER
  ALLOWED_VALUES 'ingest', 'transform', 'ai', 'app', 'admin'
  COMMENT = 'Which workload a warehouse serves, for cost attribution';

------------------------------------------------------------------------------------------
-- Access mappings: who sees which households. Empty until the data step loads them from
-- MAPPINGS_STAGE. Only SECURITYADMIN reads or writes them.
------------------------------------------------------------------------------------------

CREATE TABLE IF NOT EXISTS GOVERNANCE.ACCESS.USER_MAP (
  snowflake_user VARCHAR NOT NULL COMMENT 'Snowflake user name, such as DEMO_ADVISOR_A',
  person_type    VARCHAR NOT NULL COMMENT 'advisor, associate, branch_manager, compliance or aml_officer',
  advisor_id     VARCHAR          COMMENT 'For advisors',
  associate_id   VARCHAR          COMMENT 'For associates (designed, not built)',
  branch_id      VARCHAR          COMMENT 'For branch managers'
) COMMENT = 'One row per demo user';

CREATE TABLE IF NOT EXISTS GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD (
  advisor_id   VARCHAR NOT NULL,
  household_id VARCHAR NOT NULL,
  relationship VARCHAR NOT NULL COMMENT 'primary or secondary'
) COMMENT = 'Each household''s primary and secondary advisors';

CREATE TABLE IF NOT EXISTS GOVERNANCE.ACCESS.ADVISOR_BRANCH (
  advisor_id VARCHAR NOT NULL,
  branch_id  VARCHAR NOT NULL
) COMMENT = 'Each advisor''s branch';

CREATE TABLE IF NOT EXISTS GOVERNANCE.ACCESS.ASSOCIATE_ADVISOR (
  associate_id VARCHAR NOT NULL,
  advisor_id   VARCHAR NOT NULL
) COMMENT = 'The advisors each associate supports';

-- The mapping files arrive here, not on the batch stage, which the ingest service can write to.
CREATE STAGE IF NOT EXISTS GOVERNANCE.ACCESS.MAPPINGS_STAGE
  DIRECTORY = (ENABLE = TRUE)
  ENCRYPTION = (TYPE = 'SNOWFLAKE_SSE')
  COMMENT = 'Access mapping CSVs, uploaded and loaded by SECURITYADMIN only';

CREATE FILE FORMAT IF NOT EXISTS GOVERNANCE.ACCESS.MAPPINGS_CSV TYPE = CSV;
ALTER FILE FORMAT GOVERNANCE.ACCESS.MAPPINGS_CSV SET
  SKIP_HEADER = 1
  FIELD_OPTIONALLY_ENCLOSED_BY = '"'
  COMMENT = 'Access mapping CSVs with a header row';

-- The households the current user may see, and the scope each comes from. A scope applies
-- only when the user's mapping and a role in the session agree. Inside the review app the
-- session holds REVIEW_APP, the app owner's role, so the app's scope rests on the mapping and
-- on who may open the app. The masking functions read the advisor scope to tell an
-- advisor's own clients from the rest of their branch.
-- The associate scope is designed but not built, so it isn't here.
CREATE OR REPLACE SECURE VIEW GOVERNANCE.ACCESS.MY_HOUSEHOLDS
  COPY GRANTS
  COMMENT = 'The households the current user may see, and the scope each comes from. Read by HOUSEHOLD_ROWS, IS_MY_CLIENT and every gold view.'
AS
WITH me AS (
  SELECT person_type, advisor_id, branch_id
  FROM GOVERNANCE.ACCESS.USER_MAP
  WHERE UPPER(snowflake_user) = UPPER(CURRENT_USER())
)
-- Advisor: the advisor's own households, as primary or secondary advisor
SELECT ah.household_id, 'advisor' AS scope
FROM me
JOIN GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD AS ah ON ah.advisor_id = me.advisor_id
WHERE me.person_type = 'advisor'
  AND (IS_ROLE_IN_SESSION('ADVISOR') OR IS_ROLE_IN_SESSION('REVIEW_APP'))
UNION
-- Branch: every household of every advisor in the branch
SELECT ah.household_id, 'branch' AS scope
FROM me
JOIN GOVERNANCE.ACCESS.ADVISOR_BRANCH AS ab ON ab.branch_id = me.branch_id
JOIN GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD AS ah ON ah.advisor_id = ab.advisor_id
WHERE me.person_type = 'branch_manager'
  AND (IS_ROLE_IN_SESSION('BRANCH_MANAGER') OR IS_ROLE_IN_SESSION('REVIEW_APP'))
UNION
-- Firm: every household, for compliance and for the AML officer
SELECT ah.household_id, 'firm' AS scope
FROM me
CROSS JOIN GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD AS ah
WHERE (me.person_type = 'compliance'  AND IS_ROLE_IN_SESSION('COMPLIANCE_OFFICER'))
   OR (me.person_type = 'aml_officer' AND IS_ROLE_IN_SESSION('AML_OFFICER'));

------------------------------------------------------------------------------------------
-- Masking functions
-- The masking policies call these, and so do the gold views (README: Gold). The functions
-- the gold views call take the value and the household of its row:
--   * A gold view passes the row's household_id, so advisor-level values show only for the
--     advisor's own clients. Someone who is both advisor and branch manager sees their own
--     clients at advisor level and the rest of the branch as a branch manager would.
--   * A masking policy on a table can't see the row's household, so it passes NULL and the
--     function decides by role alone. The policies are a coarser second layer behind the views.
-- Applying a function to its own output changes nothing, so a value masked by both the view
-- and the table's policy looks the same as one masked once.
-- COPY GRANTS keeps the transform service's USAGE when a rerun replaces a function.
------------------------------------------------------------------------------------------

-- True for a household the current user serves as its advisor. The subquery doesn't
-- depend on the row, so it isn't repeated for each row.
CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.IS_MY_CLIENT(household VARCHAR)
  COPY GRANTS
  RETURNS BOOLEAN
  COMMENT = 'True for a household the current user serves as advisor'
AS
$$
  ARRAY_CONTAINS(household::VARIANT,
    (SELECT ARRAY_AGG(household_id) FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS WHERE scope = 'advisor'))
$$;

CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.MASK_TAX_ID(val VARCHAR, household VARCHAR)
  COPY GRANTS
  RETURNS VARCHAR
  COMMENT = 'Shown to transform, compliance and AML; last four digits to an advisor for their own clients; withheld otherwise'
AS
$$
  CASE
    WHEN val IS NULL THEN NULL
    WHEN IS_ROLE_IN_SESSION('TRANSFORM_SERVICE')
      OR IS_ROLE_IN_SESSION('COMPLIANCE_OFFICER')
      OR IS_ROLE_IN_SESSION('AML_OFFICER') THEN val
    WHEN IS_ROLE_IN_SESSION('ADVISOR')
      AND (household IS NULL OR GOVERNANCE.POLICIES.IS_MY_CLIENT(household)) THEN '***-**-' || RIGHT(val, 4)
    ELSE '[WITHHELD]'
  END
$$;

CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.MASK_DATE_OF_BIRTH(val DATE, household VARCHAR)
  COPY GRANTS
  RETURNS DATE
  COMMENT = 'Shown to transform, compliance and AML, and to an advisor for their own clients; null otherwise'
AS
$$
  CASE
    WHEN IS_ROLE_IN_SESSION('TRANSFORM_SERVICE')
      OR IS_ROLE_IN_SESSION('COMPLIANCE_OFFICER')
      OR IS_ROLE_IN_SESSION('AML_OFFICER') THEN val
    WHEN IS_ROLE_IN_SESSION('ADVISOR')
      AND (household IS NULL OR GOVERNANCE.POLICIES.IS_MY_CLIENT(household)) THEN val
    ELSE NULL
  END
$$;

CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.MASK_ACCOUNT_NUMBER(val VARCHAR, household VARCHAR)
  COPY GRANTS
  RETURNS VARCHAR
  COMMENT = 'Shown to transform, compliance and AML, and to an advisor for their own clients; withheld otherwise'
AS
$$
  CASE
    WHEN val IS NULL THEN NULL
    WHEN IS_ROLE_IN_SESSION('TRANSFORM_SERVICE')
      OR IS_ROLE_IN_SESSION('COMPLIANCE_OFFICER')
      OR IS_ROLE_IN_SESSION('AML_OFFICER') THEN val
    WHEN IS_ROLE_IN_SESSION('ADVISOR')
      AND (household IS NULL OR GOVERNANCE.POLICIES.IS_MY_CLIENT(household)) THEN val
    ELSE '[WITHHELD]'
  END
$$;

-- No advisor-level value exists for the original text, so household isn't used. It's there
-- so that a gold view calls every masking function the same way.
CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.MASK_UNREDACTED_TEXT(val VARCHAR, household VARCHAR)
  COPY GRANTS
  RETURNS VARCHAR
  COMMENT = 'Original note text: shown to transform and compliance; withheld otherwise'
AS
$$
  CASE
    WHEN val IS NULL THEN NULL
    WHEN IS_ROLE_IN_SESSION('TRANSFORM_SERVICE')
      OR IS_ROLE_IN_SESSION('COMPLIANCE_OFFICER') THEN val
    ELSE '[WITHHELD]'
  END
$$;

-- The next two back the masking policies only: no gold view calls them.
CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.MASK_SERVICE_ONLY_TEXT(val VARCHAR)
  COPY GRANTS
  RETURNS VARCHAR
  COMMENT = 'Any other tagged text: shown to the transform service only. Fails closed.'
AS
$$
  CASE
    WHEN val IS NULL THEN NULL
    WHEN IS_ROLE_IN_SESSION('TRANSFORM_SERVICE') THEN val
    ELSE '[WITHHELD]'
  END
$$;

CREATE OR REPLACE SECURE FUNCTION GOVERNANCE.POLICIES.MASK_RAW_RECORD(val VARIANT)
  COPY GRANTS
  RETURNS VARIANT
  COMMENT = 'Whole JSON records in bronze: shown to the transform service only'
AS
$$
  IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL)
$$;

------------------------------------------------------------------------------------------
-- Masking policies on the PII tag, one per data type, because a tag carries one policy per
-- data type. A tagged column whose type has no policy on the tag isn't masked at all, so
-- besides text, dates and JSON, the tag carries fail-closed policies for numbers, floats
-- and timestamps that show values to the transform service only. dbt should cast a PII
-- column to the type its value expects; these policies only make sure that a column of an
-- unexpected type, such as one classification tagged, is never in the clear.
--
-- Each policy is created with a placeholder body that shows nothing, then given its real
-- body with SET BODY, which works while the policy is attached. So a rerun applies an edited
-- body, and each body is written once. The logic lives in the functions above.
------------------------------------------------------------------------------------------

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_TEXT
  AS (val VARCHAR) RETURNS VARCHAR -> NULL::VARCHAR
  COMMENT = 'Text columns tagged PII';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_TEXT SET BODY ->
  CASE SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII')
    WHEN 'TAX_ID'          THEN GOVERNANCE.POLICIES.MASK_TAX_ID(val, NULL)
    WHEN 'ACCOUNT_NUMBER'  THEN GOVERNANCE.POLICIES.MASK_ACCOUNT_NUMBER(val, NULL)
    WHEN 'UNREDACTED_TEXT' THEN GOVERNANCE.POLICIES.MASK_UNREDACTED_TEXT(val, NULL)
    ELSE GOVERNANCE.POLICIES.MASK_SERVICE_ONLY_TEXT(val)
  END;

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_DATE
  AS (val DATE) RETURNS DATE -> NULL::DATE
  COMMENT = 'Date columns tagged PII';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_DATE SET BODY ->
  CASE SYSTEM$GET_TAG_ON_CURRENT_COLUMN('GOVERNANCE.TAGS.PII')
    WHEN 'DATE_OF_BIRTH' THEN GOVERNANCE.POLICIES.MASK_DATE_OF_BIRTH(val, NULL)
    ELSE IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL)
  END;

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_VARIANT
  AS (val VARIANT) RETURNS VARIANT -> NULL::VARIANT
  COMMENT = 'JSON columns tagged PII';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_VARIANT SET BODY ->
  GOVERNANCE.POLICIES.MASK_RAW_RECORD(val);

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_NUMBER
  AS (val NUMBER) RETURNS NUMBER -> NULL::NUMBER
  COMMENT = 'Number columns tagged PII: transform service only. Fails closed.';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_NUMBER SET BODY ->
  IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL);

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_FLOAT
  AS (val FLOAT) RETURNS FLOAT -> NULL::FLOAT
  COMMENT = 'Float columns tagged PII: transform service only. Fails closed.';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_FLOAT SET BODY ->
  IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL);

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_TIMESTAMP_NTZ
  AS (val TIMESTAMP_NTZ) RETURNS TIMESTAMP_NTZ -> NULL::TIMESTAMP_NTZ
  COMMENT = 'TIMESTAMP_NTZ columns tagged PII: transform service only. Fails closed.';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_TIMESTAMP_NTZ SET BODY ->
  IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL);

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_TIMESTAMP_LTZ
  AS (val TIMESTAMP_LTZ) RETURNS TIMESTAMP_LTZ -> NULL::TIMESTAMP_LTZ
  COMMENT = 'TIMESTAMP_LTZ columns tagged PII: transform service only. Fails closed.';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_TIMESTAMP_LTZ SET BODY ->
  IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL);

CREATE MASKING POLICY IF NOT EXISTS GOVERNANCE.POLICIES.PII_TIMESTAMP_TZ
  AS (val TIMESTAMP_TZ) RETURNS TIMESTAMP_TZ -> NULL::TIMESTAMP_TZ
  COMMENT = 'TIMESTAMP_TZ columns tagged PII: transform service only. Fails closed.';
ALTER MASKING POLICY GOVERNANCE.POLICIES.PII_TIMESTAMP_TZ SET BODY ->
  IFF(IS_ROLE_IN_SESSION('TRANSFORM_SERVICE'), val, NULL);

-- Attach each policy the PII tag doesn't carry yet. The block checks the tag first, so a
-- rerun attaches only what's new, and any error stops the run.
EXECUTE IMMEDIATE $$
DECLARE
  wanted CURSOR FOR
    SELECT value::VARCHAR AS policy_name
    FROM TABLE(FLATTEN(INPUT => ARRAY_CONSTRUCT(
      'PII_TEXT', 'PII_DATE', 'PII_VARIANT', 'PII_NUMBER', 'PII_FLOAT',
      'PII_TIMESTAMP_NTZ', 'PII_TIMESTAMP_LTZ', 'PII_TIMESTAMP_TZ')));
  attached ARRAY;
  added VARCHAR DEFAULT '';
BEGIN
  SELECT ARRAY_AGG(policy_name) INTO :attached
  FROM TABLE(GOVERNANCE.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'GOVERNANCE.TAGS.PII', REF_ENTITY_DOMAIN => 'TAG'));
  FOR w IN wanted DO
    IF (NOT ARRAY_CONTAINS(w.policy_name::VARIANT, attached)) THEN
      EXECUTE IMMEDIATE 'ALTER TAG GOVERNANCE.TAGS.PII SET MASKING POLICY GOVERNANCE.POLICIES.' || w.policy_name;
      added := added || ' ' || w.policy_name;
    END IF;
  END FOR;
  IF (added = '') THEN
    RETURN 'Skipped: the PII tag already carries all eight masking policies';
  END IF;
  RETURN 'Set on the PII tag:' || added;
END;
$$;

------------------------------------------------------------------------------------------
-- Row access policies, created and given their bodies the same way as the masking policies.
------------------------------------------------------------------------------------------

-- The argument is named household_id because a tag-based policy binds to the column with the
-- same name and data type. Service roles see every household; their grants decide what they read.
-- Snowflake rejects household_id IN (SELECT ... FROM MY_HOUSEHOLDS) here ("Unsupported subquery
-- type cannot be evaluated inside ROW ACCESS POLICY"). So the policy reads the user's households
-- into an array with a subquery that doesn't refer to the row, which runs once per query, and
-- checks the row against the array. IS_MY_CLIENT does the same for the masking functions.
CREATE ROW ACCESS POLICY IF NOT EXISTS GOVERNANCE.POLICIES.HOUSEHOLD_ROWS
  AS (household_id VARCHAR) RETURNS BOOLEAN -> FALSE
  COMMENT = 'Rows of households the user may see. Silver tables, the review queue, and gold through the schema tag.';
ALTER ROW ACCESS POLICY GOVERNANCE.POLICIES.HOUSEHOLD_ROWS SET BODY ->
  IS_ROLE_IN_SESSION('TRANSFORM_SERVICE')
  OR IS_ROLE_IN_SESSION('SEARCH_OWNER')
  OR IS_ROLE_IN_SESSION('DRAFTING_SERVICE')
  OR ARRAY_CONTAINS(household_id::VARIANT,
       (SELECT ARRAY_AGG(mine.household_id) FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS AS mine));

-- Suspicious-activity flags: the AML officer, never while an agent is running, and the
-- transform service that builds them. The IS_AGENT_ACTIVATED context function is read through
-- SYS_CONTEXT. Comparing it to FALSE fails closed: if it ever returned nothing, the AML officer
-- would see no rows.
CREATE ROW ACCESS POLICY IF NOT EXISTS GOVERNANCE.POLICIES.AML_ONLY
  AS (flag_id VARCHAR) RETURNS BOOLEAN -> FALSE
  COMMENT = 'Flags tables in bronze, silver and AML';
ALTER ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY SET BODY ->
  IS_ROLE_IN_SESSION('TRANSFORM_SERVICE')
  OR (IS_ROLE_IN_SESSION('AML_OFFICER')
      AND SYS_CONTEXT('SNOWFLAKE$CURRENT', 'IS_AGENT_ACTIVATED')::BOOLEAN = FALSE);

-- Gold: the tag on the GOLD schema carries HOUSEHOLD_ROWS to every table with a household_id
-- column, including one dbt has just rebuilt (README: Gold). The block checks the tag first,
-- so a rerun skips it. Tag-based row access policies are in preview, so if setting it fails,
-- the block reports a WARN with the error and the run goes on; the test's check on a gold
-- table granted by mistake then fails too.
EXECUTE IMMEDIATE $$
DECLARE
  attached INTEGER;
BEGIN
  SELECT COUNT(*) INTO :attached
  FROM TABLE(GOVERNANCE.INFORMATION_SCHEMA.POLICY_REFERENCES(
    REF_ENTITY_NAME => 'GOVERNANCE.TAGS.HOUSEHOLD_ROWS', REF_ENTITY_DOMAIN => 'TAG'))
  WHERE policy_name = 'HOUSEHOLD_ROWS';
  IF (attached > 0) THEN
    RETURN 'Skipped: the HOUSEHOLD_ROWS tag already carries its row access policy';
  END IF;
  BEGIN
    ALTER TAG GOVERNANCE.TAGS.HOUSEHOLD_ROWS SET ROW ACCESS POLICY GOVERNANCE.POLICIES.HOUSEHOLD_ROWS;
  EXCEPTION
    WHEN STATEMENT_ERROR THEN
      RETURN 'WARN: gold tables have no row access policy behind their views, because the HOUSEHOLD_ROWS '
        || 'policy could not be set on its tag. Check that tag-based row access policies (preview) '
        || 'are available on this account. Error ' || SQLCODE || ' (' || SQLSTATE || '): ' || SQLERRM;
  END;
  RETURN 'Set the HOUSEHOLD_ROWS row access policy on its tag';
END;
$$;
ALTER SCHEMA WEALTH.GOLD SET TAG GOVERNANCE.TAGS.HOUSEHOLD_ROWS = 'household_id';

------------------------------------------------------------------------------------------
-- Audit
------------------------------------------------------------------------------------------

-- Users granted two roles that mustn't be combined. It reads grants to users, so SYSADMIN
-- inheriting every role doesn't count. Account usage can lag by up to two hours.
-- AGENT_ACTIVITY comes with the AI layer.
CREATE OR REPLACE SECURE VIEW GOVERNANCE.AUDIT.ROLE_CONFLICTS
  COPY GRANTS
  COMMENT = 'Users who hold two roles that must not be combined'
AS
WITH conflicts AS (
  SELECT column1 AS role_a, column2 AS role_b
  FROM VALUES
    ('ADVISOR', 'COMPLIANCE_OFFICER'),
    ('BRANCH_MANAGER', 'COMPLIANCE_OFFICER'),
    ('ADVISOR', 'AML_OFFICER'),
    ('BRANCH_MANAGER', 'AML_OFFICER')
),
user_roles AS (
  SELECT grantee_name AS user_name, role
  FROM SNOWFLAKE.ACCOUNT_USAGE.GRANTS_TO_USERS
  WHERE deleted_on IS NULL
)
SELECT a.user_name, c.role_a, c.role_b
FROM conflicts AS c
JOIN user_roles AS a ON a.role = c.role_a
JOIN user_roles AS b ON b.role = c.role_b AND b.user_name = a.user_name;

------------------------------------------------------------------------------------------
-- Who may use the governance objects. Nobody but SECURITYADMIN can change them.
------------------------------------------------------------------------------------------

-- The transform service (dbt) tags columns, attaches policies to silver tables, and builds
-- gold views that call the masking functions and MY_HOUSEHOLDS. It has no mapping row, so
-- MY_HOUSEHOLDS returns nothing to it.
GRANT USAGE ON DATABASE GOVERNANCE TO ROLE TRANSFORM_SERVICE;
GRANT USAGE ON SCHEMA GOVERNANCE.TAGS     TO ROLE TRANSFORM_SERVICE;
GRANT USAGE ON SCHEMA GOVERNANCE.POLICIES TO ROLE TRANSFORM_SERVICE;
GRANT USAGE ON SCHEMA GOVERNANCE.ACCESS   TO ROLE TRANSFORM_SERVICE;
GRANT APPLY ON TAG GOVERNANCE.TAGS.PII TO ROLE TRANSFORM_SERVICE;
GRANT APPLY ON ROW ACCESS POLICY GOVERNANCE.POLICIES.HOUSEHOLD_ROWS TO ROLE TRANSFORM_SERVICE;
GRANT APPLY ON ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY       TO ROLE TRANSFORM_SERVICE;
GRANT USAGE ON ALL FUNCTIONS IN SCHEMA GOVERNANCE.POLICIES TO ROLE TRANSFORM_SERVICE;
GRANT SELECT ON VIEW GOVERNANCE.ACCESS.MY_HOUSEHOLDS TO ROLE TRANSFORM_SERVICE;

-- SYSADMIN tags bronze columns and warehouses, and attaches the policies to the bronze flags
-- tables and the review queue.
GRANT USAGE ON DATABASE GOVERNANCE TO ROLE SYSADMIN;
GRANT USAGE ON SCHEMA GOVERNANCE.TAGS     TO ROLE SYSADMIN;
GRANT USAGE ON SCHEMA GOVERNANCE.POLICIES TO ROLE SYSADMIN;
GRANT APPLY ON TAG GOVERNANCE.TAGS.PII         TO ROLE SYSADMIN;
GRANT APPLY ON TAG GOVERNANCE.TAGS.COST_CENTER TO ROLE SYSADMIN;
GRANT APPLY ON ROW ACCESS POLICY GOVERNANCE.POLICIES.HOUSEHOLD_ROWS TO ROLE SYSADMIN;
GRANT APPLY ON ROW ACCESS POLICY GOVERNANCE.POLICIES.AML_ONLY       TO ROLE SYSADMIN;

-- Compliance reads the audit views.
GRANT USAGE ON DATABASE GOVERNANCE TO ROLE COMPLIANCE_OFFICER;
GRANT USAGE ON SCHEMA GOVERNANCE.AUDIT TO ROLE COMPLIANCE_OFFICER;
GRANT SELECT ON VIEW GOVERNANCE.AUDIT.ROLE_CONFLICTS TO ROLE COMPLIANCE_OFFICER;
