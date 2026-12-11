-- PRICES_DAILY has a close for every universe ticker on every trading day from the first history
-- date through its latest date, and none on any other date (design plan, Decision 9). Returns
-- each date that breaks the rule.
WITH bounds AS (
    SELECT '{{ var("history_start") }}'::DATE AS first_day, MAX(business_date) AS last_day
    FROM {{ ref('prices_daily') }}
),

spine AS (
    SELECT DATEADD(day, ROW_NUMBER() OVER (ORDER BY SEQ4()) - 1, b.first_day) AS day, b.last_day
    FROM bounds AS b, TABLE(GENERATOR(ROWCOUNT => 2000))
),

trading_days AS (
    SELECT s.day
    FROM spine AS s
    LEFT JOIN {{ ref('market_holidays') }} AS h ON h.market_date = s.day AND h.status = 'CLOSED'
    WHERE s.day <= s.last_day AND DAYOFWEEKISO(s.day) <= 5 AND h.market_date IS NULL
),

closes AS (
    SELECT business_date AS day, COUNT(*) AS closes
    FROM {{ ref('prices_daily') }}
    GROUP BY business_date
)

SELECT COALESCE(t.day, c.day) AS day, COALESCE(c.closes, 0) AS closes, t.day IS NOT NULL AS is_trading_day
FROM trading_days AS t
FULL OUTER JOIN closes AS c ON c.day = t.day
WHERE t.day IS NULL
   OR COALESCE(c.closes, 0) <> (SELECT COUNT(*) FROM {{ ref('universe') }})
