{{ config(alias='TRANSACTIONS_BASE', materialized='incremental', incremental_strategy='merge', unique_key='transaction_id') }}
-- Every transaction, with its signed amount and Mountain Time timestamp (README, Gold: Views).
-- Incremental like silver's TRANSACTIONS, merging the rows loaded since the last run.
SELECT
    transaction_id,
    business_date,
    account_number,
    household_id,
    type,
    ticker,
    quantity,
    price,
    amount,
    method,
    traded_at,
    _loaded_at
FROM {{ ref('transactions') }}
{% if is_incremental() %}
WHERE _loaded_at > (SELECT MAX(_loaded_at) FROM {{ this }})
{% endif %}
