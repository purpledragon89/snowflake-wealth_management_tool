{{ config(alias='PERFORMANCE_DAILY_BASE', materialized='incremental', incremental_strategy='delete+insert', unique_key='business_date') }}

{#
  Each household's value, flows and returns on each business date (README, Gold: Calculations).

  - Daily return: (market value - prior market value - net flows) / prior market value. Net flows
    are deposits minus withdrawals (withdrawals are already negative), treated as arriving at the
    end of the day. Fees aren't flows, so returns are net of fees; dividends and interest stay in
    the account as cash, so they count as return. A household's first day has no return.
  - Period returns link the daily returns, EXP(SUM(LN(1 + r))) - 1, over the month, quarter and
    year to date and since the history began.

  Incremental: a later day's period returns depend on every earlier day, so a run recomputes every
  date from the earliest one whose holdings or transactions changed, and replaces those dates.
#}

WITH holdings AS (
    SELECT household_id, business_date, SUM(market_value) AS market_value, MAX(_loaded_at) AS holdings_loaded_at
    FROM {{ ref('gold_holdings_daily_base') }}
    GROUP BY household_id, business_date
),

flows AS (
    SELECT household_id, business_date, SUM(amount) AS net_flows, MAX(_loaded_at) AS transactions_loaded_at
    FROM {{ ref('gold_transactions_base') }}
    WHERE type IN ('DEPOSIT', 'WITHDRAWAL')
    GROUP BY household_id, business_date
),

daily AS (
    SELECT
        h.household_id,
        h.business_date,
        h.market_value,
        COALESCE(f.net_flows, 0)                                                        AS net_flows,
        LAG(h.market_value) OVER (PARTITION BY h.household_id ORDER BY h.business_date)  AS prior_market_value,
        h.holdings_loaded_at,
        f.transactions_loaded_at
    FROM holdings AS h
    LEFT JOIN flows AS f ON f.household_id = h.household_id AND f.business_date = h.business_date
),

returns AS (
    SELECT
        *,
        ((market_value - prior_market_value - net_flows) / NULLIF(prior_market_value, 0))::FLOAT AS daily_return
    FROM daily
),

linked AS (
    SELECT
        household_id,
        business_date,
        market_value,
        prior_market_value,
        net_flows,
        daily_return,
        EXP(SUM(LN(1 + daily_return)) OVER (
            PARTITION BY household_id, DATE_TRUNC('month', business_date)
            ORDER BY business_date ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)) - 1 AS month_to_date_return,
        EXP(SUM(LN(1 + daily_return)) OVER (
            PARTITION BY household_id, DATE_TRUNC('quarter', business_date)
            ORDER BY business_date ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)) - 1 AS quarter_to_date_return,
        EXP(SUM(LN(1 + daily_return)) OVER (
            PARTITION BY household_id, DATE_TRUNC('year', business_date)
            ORDER BY business_date ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)) - 1 AS year_to_date_return,
        EXP(SUM(LN(1 + daily_return)) OVER (
            PARTITION BY household_id
            ORDER BY business_date ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW)) - 1 AS since_start_return,
        GREATEST(holdings_loaded_at, COALESCE(transactions_loaded_at, holdings_loaded_at)) AS _loaded_at
    FROM returns
)

SELECT *
FROM linked
{% if is_incremental() %}
WHERE business_date >= (
    SELECT COALESCE(MIN(business_date), '9999-12-31'::DATE)
    FROM linked
    WHERE _loaded_at > (SELECT MAX(_loaded_at) FROM {{ this }})
)
{% endif %}
