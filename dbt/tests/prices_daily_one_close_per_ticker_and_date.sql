-- PRICES_DAILY holds one close per ticker and date.
SELECT ticker, business_date, COUNT(*) AS closes
FROM {{ ref('prices_daily') }}
GROUP BY ticker, business_date
HAVING COUNT(*) > 1
