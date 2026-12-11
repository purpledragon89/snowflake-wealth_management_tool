{{ config(alias='HOLDINGS_DAILY_BASE', materialized='incremental', incremental_strategy='delete+insert', unique_key='business_date') }}

{#
  Every account's holdings at each day's close, valued at PRICES_DAILY's close, cash at 1.00
  (README, Gold: Calculations). Weight is the position's share of its household's assets that day,
  in percent; summing it over a household's accounts gives the household's weight in a security,
  which is what the concentration limit applies to.

  Incremental like POSITIONS_DAILY: each date with positions loaded since the last run is rebuilt
  whole, so a restated file replaces its date here too.
#}

WITH positions AS (
    SELECT *
    FROM {{ ref('positions_daily') }}
    {% if is_incremental() %}
    WHERE business_date IN (
        SELECT business_date
        FROM {{ ref('positions_daily') }}
        WHERE _loaded_at > (SELECT MAX(_loaded_at) FROM {{ this }})
    )
    {% endif %}
),

valued AS (
    SELECT
        p.business_date,
        p.account_number,
        p.household_id,
        p.ticker,
        p.is_cash,
        IFF(p.is_cash, 'CASH', s.security_type)     AS security_type,
        IFF(p.is_cash, 'CASH', s.asset_class)       AS asset_class,
        s.sector,
        p.quantity,
        IFF(p.is_cash, 1, c.close)                  AS price,
        ROUND(p.quantity * IFF(p.is_cash, 1, c.close), 2) AS market_value,
        p.cost_basis_total                          AS cost_basis,
        p._loaded_at
    FROM positions AS p
    LEFT JOIN {{ ref('securities') }} AS s ON s.ticker = p.ticker
    LEFT JOIN {{ ref('prices_daily') }} AS c ON c.ticker = p.ticker AND c.business_date = p.business_date
)

SELECT
    business_date,
    account_number,
    household_id,
    ticker,
    is_cash,
    security_type,
    asset_class,
    sector,
    quantity,
    price,
    market_value,
    cost_basis,
    market_value - cost_basis                                       AS unrealized_gain,
    100 * market_value
        / NULLIF(SUM(market_value) OVER (PARTITION BY household_id, business_date), 0) AS weight_in_household_pct,
    _loaded_at
FROM valued
