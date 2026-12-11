{{ config(materialized='incremental', incremental_strategy='merge', unique_key='transaction_id') }}

{#
  Every custodian transaction, one row each (spec, 7). Staging has already rebuilt the ID and
  account number, set the sign from the type, and turned the Eastern trade time into Mountain
  Time. This model adds:

  - One row per transaction_id, from the latest file, then the latest version and load.
  - Old tickers mapped to current ones through ticker_aliases, using the mapping in effect on the
    business date (valid_to is the last date a mapping applies).
  - The account's household, for the row access policy and gold.

  Incremental on when a file was loaded, merging on transaction_id, so a corrected file replaces
  the rows it resends.
#}

WITH latest AS (
    SELECT *
    FROM {{ ref('stg_custodian__transactions') }}
    WHERE {{ only_loaded('custodian', 'transactions') }}
    {% if is_incremental() %}
      AND _loaded_at > (SELECT MAX(_loaded_at) FROM {{ this }})
    {% endif %}
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY transaction_id
        ORDER BY _business_date DESC, _file_version DESC, _loaded_at DESC, _file_row_number DESC
    ) = 1
)

SELECT
    t.transaction_id,
    t.business_date,
    t.account_number,
    a.household_id,
    t.type,
    COALESCE(al.new_ticker, t.ticker)   AS ticker,
    t.quantity,
    t.price,
    t.amount,
    t.method,
    t.traded_at,
    t._file_name,
    t._file_version,
    t._loaded_at
FROM latest AS t
LEFT JOIN {{ ref('ticker_aliases') }} AS al
  ON al.old_ticker = t.ticker
 AND t.business_date >= al.valid_from
 AND t.business_date <= COALESCE(al.valid_to, '9999-12-31'::DATE)
LEFT JOIN {{ ref('accounts') }} AS a ON a.account_number = t.account_number
