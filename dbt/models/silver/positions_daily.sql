{{ config(materialized='incremental', incremental_strategy='delete+insert', unique_key='business_date') }}

{#
  Every account's holdings at the close of each business date, cash included (spec, 6).

  - Each file is a full snapshot, so a date's rows all come from its latest loaded version, and a
    restated version replaces the whole date: delete+insert on business_date.
  - Incremental on when a file was loaded, not on its date. The restated 2026-08-21 file (v2)
    arrives with 2026-08-24's files, so it must be picked up after later dates are in.
  - Zero-quantity rows are positions closed that day, left in the file; they're dropped.
  - price, avg_cost_per_share and unrealized_gain are derived as the spec gives them. The price is
    a check against PRICES_DAILY, not a second price source.
#}

WITH loaded AS (
    SELECT *
    FROM {{ ref('stg_custodian__positions') }}
    WHERE {{ only_loaded('custodian', 'positions') }}
),

latest AS (
    SELECT *
    FROM loaded
    {% if is_incremental() %}
    WHERE _business_date IN (
        SELECT _business_date
        FROM loaded
        WHERE _loaded_at > (SELECT MAX(_loaded_at) FROM {{ this }})
    )
    {% endif %}
    QUALIFY _file_version = MAX(_file_version) OVER (PARTITION BY _business_date)
)

SELECT
    p._business_date                                        AS business_date,
    p.account_number,
    a.household_id,
    p.ticker,
    p.ticker = 'CASH'                                       AS is_cash,
    p.quantity,
    p.cost_basis_total,
    p.market_value,
    ROUND(p.market_value / NULLIF(p.quantity, 0), 4)        AS price,
    ROUND(p.cost_basis_total / NULLIF(p.quantity, 0), 4)    AS avg_cost_per_share,
    p.market_value - p.cost_basis_total                     AS unrealized_gain,
    p._file_name,
    p._file_version,
    p._loaded_at
FROM latest AS p
LEFT JOIN {{ ref('accounts') }} AS a ON a.account_number = p.account_number
WHERE p.quantity <> 0
