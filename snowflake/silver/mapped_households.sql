-- GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS (README, Governance: Audit; step 3's build plan, step 6).
-- Each household in the access mappings, with its primary advisor and whether that advisor has a
-- branch. Every scope, compliance's included, reaches households through ADVISOR_HOUSEHOLD and
-- ADVISOR_BRANCH, so a household in silver that's missing here, or whose advisor has no branch,
-- would disappear for every business role.
--
-- SECURITYADMIN owns it, because only SECURITYADMIN reads the mappings. It reads the mappings
-- only, never silver, so it needs no grant on a dbt table and can be made before dbt builds
-- anything. The transform service reads it for the dbt test unmapped_households_is_empty, which
-- compares SILVER.HOUSEHOLDS against it. It shows household and advisor IDs only, which the
-- transform service already reads in the CRM; never the users.
--
-- Run by snowflake/run_step3.sh. Safe to rerun.

USE ROLE SECURITYADMIN;
USE SECONDARY ROLES NONE;
USE WAREHOUSE ADMIN_WH;

CREATE OR REPLACE SECURE VIEW GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS
  COPY GRANTS
  COMMENT = 'Each household in ADVISOR_HOUSEHOLD with a primary advisor, and whether that advisor has a branch. For the dbt test unmapped_households_is_empty.'
AS
SELECT
  p.household_id,
  p.advisor_id                        AS primary_advisor_id,
  BOOLOR_AGG(b.advisor_id IS NOT NULL) AS advisor_has_branch
FROM GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD AS p
LEFT JOIN GOVERNANCE.ACCESS.ADVISOR_BRANCH AS b
  ON b.advisor_id = p.advisor_id
WHERE p.relationship = 'primary'
GROUP BY p.household_id, p.advisor_id;

GRANT USAGE ON SCHEMA GOVERNANCE.AUDIT TO ROLE TRANSFORM_SERVICE;
GRANT SELECT ON VIEW GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS TO ROLE TRANSFORM_SERVICE;
