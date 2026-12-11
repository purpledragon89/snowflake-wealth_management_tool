-- Every household's active clients share one risk profile, so the household's profile, which
-- gold takes from its clients, is unambiguous. If a CRM change ever split them, HOUSEHOLDS would
-- fall back to the most conservative one; this test makes the split visible. Returns each one.
SELECT household_id, client_risk_profiles
FROM {{ ref('gold_households_base') }}
WHERE client_risk_profiles > 1
