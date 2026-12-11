-- Each household's actual weights and its targets each add up to 100% across the asset classes
-- (README, Gold: Calculations). Returns each household that doesn't.
SELECT household_id, SUM(actual_pct) AS actual_total, SUM(target_pct) AS target_total
FROM {{ ref('gold_allocation_base') }}
GROUP BY household_id
HAVING ABS(SUM(actual_pct) - 100) > 0.0001
    OR ABS(SUM(target_pct) - 100) > 0.0001
