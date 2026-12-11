{{ config(alias='ALLOCATION_BASE') }}

{#
  Each household's actual weight by asset class on the latest business date, against its target
  (README, Gold: Calculations). The target is the latest investment policy statement's, the one
  HOUSEHOLDS uses, otherwise its risk profile's model portfolio. Drift is actual minus target, in
  percentage points. Every asset class gets a row, held or not.
#}

WITH as_of AS (
    SELECT MAX(business_date) AS business_date
    FROM {{ ref('gold_holdings_daily_base') }}
),

actual AS (
    SELECT h.household_id, h.asset_class, SUM(h.market_value) AS market_value
    FROM {{ ref('gold_holdings_daily_base') }} AS h
    JOIN as_of ON as_of.business_date = h.business_date
    GROUP BY h.household_id, h.asset_class
),

totals AS (
    SELECT household_id, SUM(market_value) AS total
    FROM actual
    GROUP BY household_id
    HAVING SUM(market_value) > 0
),

statements AS (
    SELECT hh.household_id, t.target_us_equity_pct, t.target_intl_equity_pct, t.target_bonds_pct, t.target_cash_pct
    FROM {{ ref('gold_households_base') }} AS hh
    JOIN {{ ref('ips_terms') }} AS t ON t.file_name = hh.statement_file_name
),

statement_targets AS (
    SELECT household_id, 'US_EQUITY' AS asset_class, target_us_equity_pct AS target_pct FROM statements
    UNION ALL
    SELECT household_id, 'INTL_EQUITY', target_intl_equity_pct FROM statements
    UNION ALL
    SELECT household_id, 'BOND', target_bonds_pct FROM statements
    UNION ALL
    SELECT household_id, 'CASH', target_cash_pct FROM statements
),

model_targets AS (
    SELECT hh.household_id, m.asset_class, m.target_pct
    FROM {{ ref('gold_households_base') }} AS hh
    JOIN {{ ref('model_portfolios') }} AS m ON m.risk_profile = hh.risk_profile
),

classes AS (
    SELECT DISTINCT asset_class FROM {{ ref('model_portfolios') }}
)

SELECT
    t.household_id,
    c.asset_class,
    as_of.business_date                                             AS as_of,
    COALESCE(a.market_value, 0)                                     AS market_value,
    100 * COALESCE(a.market_value, 0) / t.total                     AS actual_pct,
    COALESCE(st.target_pct, mt.target_pct)                          AS target_pct,
    IFF(st.target_pct IS NOT NULL, 'investment policy statement', 'model portfolio') AS target_source,
    100 * COALESCE(a.market_value, 0) / t.total - COALESCE(st.target_pct, mt.target_pct) AS drift_pct
FROM totals AS t
CROSS JOIN classes AS c
CROSS JOIN as_of
LEFT JOIN actual AS a ON a.household_id = t.household_id AND a.asset_class = c.asset_class
LEFT JOIN statement_targets AS st ON st.household_id = t.household_id AND st.asset_class = c.asset_class
LEFT JOIN model_targets AS mt ON mt.household_id = t.household_id AND mt.asset_class = c.asset_class
