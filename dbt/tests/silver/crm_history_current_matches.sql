-- Each record's current version in CLIENTS_HISTORY and HOUSEHOLDS_HISTORY is the record CLIENTS
-- and HOUSEHOLDS hold, and every record in one is in the other (build plan, step 5). Compares the
-- fields gold uses. Returns each record that disagrees.
SELECT 'client' AS entity, COALESCE(h.client_id, c.client_id) AS record_id
FROM (SELECT * FROM {{ ref('clients_history') }} WHERE is_current) AS h
FULL OUTER JOIN {{ ref('clients') }} AS c ON c.client_id = h.client_id
WHERE h.client_id IS NULL
   OR c.client_id IS NULL
   OR h.household_id IS DISTINCT FROM c.household_id
   OR h.risk_profile IS DISTINCT FROM c.risk_profile
   OR h.risk_score IS DISTINCT FROM c.risk_score
   OR h.kyc_status IS DISTINCT FROM c.kyc_status
   OR h.advisor_id IS DISTINCT FROM c.advisor_id
   OR h.is_active IS DISTINCT FROM c.is_active
   OR h.valid_from IS DISTINCT FROM c.updated_at

UNION ALL

SELECT 'household', COALESCE(h.household_id, c.household_id)
FROM (SELECT * FROM {{ ref('households_history') }} WHERE is_current) AS h
FULL OUTER JOIN {{ ref('households') }} AS c ON c.household_id = h.household_id
WHERE h.household_id IS NULL
   OR c.household_id IS NULL
   OR h.primary_advisor_id IS DISTINCT FROM c.primary_advisor_id
   OR h.branch_id IS DISTINCT FROM c.branch_id
   OR h.fee_tier IS DISTINCT FROM c.fee_tier
   OR h.is_active IS DISTINCT FROM c.is_active
   OR h.valid_from IS DISTINCT FROM c.updated_at
