{{ config(materialized='view') }}

-- The demo's today (design plan, Decision 1): the latest date of SPY's close in the free
-- Marketplace listing, which publishes about a quarter behind. This view is the one place it's
-- defined. The flow reads it at the start of each run (wealth_pipeline.snowflake_io.demo_today),
-- and any model that would otherwise use CURRENT_DATE() uses it instead.
SELECT MAX(date) AS demo_today
FROM {{ source('marketplace', 'stock_price_timeseries') }}
WHERE ticker = 'SPY'
  AND variable_name = 'Post-Market Close'
