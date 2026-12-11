-- No close moves more than 40% from the previous trading day's. With no split in the universe,
-- that's almost certainly bad data, which Yahoo occasionally serves (design plan, Decision 8).
SELECT ticker, business_date, close, previous_close
FROM (
    SELECT ticker, business_date, close,
           LAG(close) OVER (PARTITION BY ticker ORDER BY business_date) AS previous_close
    FROM {{ ref('prices_daily') }}
)
WHERE previous_close IS NOT NULL
  AND ABS(close / previous_close - 1) > 0.40
