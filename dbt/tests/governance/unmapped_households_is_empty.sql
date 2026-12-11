-- No active household in silver is missing from the access mappings (README, Governance: Audit).
-- Every scope reaches households through ADVISOR_HOUSEHOLD and ADVISOR_BRANCH, so a household
-- missing there would disappear for every business role, compliance included, without anyone
-- knowing. The transform service can't read the mappings, so it reads SECURITYADMIN's
-- GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS (snowflake/silver/mapped_households.sql), IDs only.
-- Returns each unmapped household and why.
SELECT
    h.household_id,
    IFF(m.household_id IS NULL,
        'no primary advisor in ADVISOR_HOUSEHOLD',
        'primary advisor ' || m.primary_advisor_id || ' has no branch in ADVISOR_BRANCH') AS problem
FROM {{ ref('households') }} AS h
LEFT JOIN {{ source('governance_audit', 'mapped_households') }} AS m
  ON m.household_id = h.household_id
WHERE h.is_active
  AND (m.household_id IS NULL OR NOT m.advisor_has_branch)
