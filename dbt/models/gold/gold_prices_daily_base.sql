{{ config(alias='PRICES_DAILY_BASE') }}
-- Public reference data: each security's close on each trading day, from silver's insert-only
-- PRICES_DAILY. No household, so its view has no row filter.
SELECT ticker, business_date, close
FROM {{ ref('prices_daily') }}
