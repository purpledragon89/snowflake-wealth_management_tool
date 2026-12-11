-- An account held by one client belongs to that client's household. A disagreement would put an
-- account in front of the wrong advisor. Returns each account that disagrees.
SELECT a.account_number, a.household_id, c.client_id, c.household_id AS client_household_id
FROM {{ ref('accounts') }} AS a
JOIN {{ ref('clients') }} AS c ON c.client_id = a.client_id
WHERE a.household_id <> c.household_id
