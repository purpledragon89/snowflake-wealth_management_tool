-- The generator plants six concentrated households, each holding one stock at 16% to 26% of its
-- assets (design plan, Part C). On the history's first day, each has an individual stock above its
-- concentration limit, summed over all its accounts, and the Whitfields' limit (HH-00045) comes
-- from their investment policy statement. Other households may drift over 10% with the market, so
-- this doesn't require the six to be the only ones. Returns each planted household that fails.
WITH planted (household_id) AS (
    SELECT * FROM VALUES ('HH-00009'), ('HH-00030'), ('HH-00045'), ('HH-00080'), ('HH-00085'), ('HH-00095')
),

first_day_weights AS (
    SELECT household_id, ticker, SUM(weight_in_household_pct) AS weight_pct
    FROM {{ ref('gold_holdings_daily_base') }}
    WHERE business_date = '{{ var("history_start") }}'::DATE
      AND security_type = 'EQUITY'
    GROUP BY household_id, ticker
),

largest AS (
    SELECT household_id, MAX(weight_pct) AS largest_weight_pct
    FROM first_day_weights
    GROUP BY household_id
)

SELECT p.household_id, l.largest_weight_pct, h.concentration_limit_pct, h.limit_source
FROM planted AS p
LEFT JOIN largest AS l USING (household_id)
LEFT JOIN {{ ref('gold_households_base') }} AS h USING (household_id)
WHERE l.largest_weight_pct IS NULL
   OR l.largest_weight_pct <= h.concentration_limit_pct
   OR (p.household_id = 'HH-00045' AND h.limit_source <> 'investment policy statement')
