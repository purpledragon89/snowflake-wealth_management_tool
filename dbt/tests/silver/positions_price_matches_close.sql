{{ config(tags=['after_load']) }}
-- Tagged after_load: it reads PRICES_DAILY and tables filled from other sources, so the
-- flow's per-date closes build (record_closes) must skip it; the end-of-run build runs it.
-- Each derived price is within a cent of that day's close in PRICES_DAILY, and cash is at 1.00
-- (spec, 6). The custodian's market value is quantity times the close, rounded to the cent, so a
-- wider gap is a price break. A position with no close that day fails too. Returns each break.
SELECT p.business_date, p.account_number, p.ticker, p.price, c.close
FROM {{ ref('positions_daily') }} AS p
LEFT JOIN {{ ref('prices_daily') }} AS c
  ON c.ticker = p.ticker AND c.business_date = p.business_date
WHERE (p.is_cash AND p.price <> 1)
   OR (NOT p.is_cash AND (c.close IS NULL OR ABS(p.price - c.close) > 0.01))
