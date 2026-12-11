-- Custodian transactions, one row per transaction per file, cleaned (spec, 7). The account
-- number arrives in two columns and the time in US Eastern; a few amounts carry the wrong sign
-- and a few tickers are written as variants. Old tickers such as FB are mapped to current ones
-- in TRANSACTIONS, because that needs the date-ranged alias seed.
SELECT
    {{ clean_transaction_id('transaction_id') }}                        AS transaction_id,
    {{ clean_date('business_date') }}                                   AS business_date,
    {{ account_number('office_code', 'account_no') }}                   AS account_number,
    UPPER(TRIM(type))                                                   AS type,
    {{ clean_ticker(sent('ticker')) }}                                  AS ticker,
    TRY_TO_DECIMAL(REPLACE({{ sent('quantity') }}, ',', ''), 18, 4)     AS quantity,
    TRY_TO_DECIMAL(REGEXP_REPLACE({{ sent('price') }}, '[$,]', ''), 18, 4) AS price,
    {{ signed_amount('type', clean_money('amount')) }}                  AS amount,
    UPPER({{ sent('method') }})                                         AS method,
    {{ eastern_to_mountain('trade_date', 'trade_time') }}               AS traded_at,
    {{ file_columns() }}
FROM {{ source('bronze', 'custodian_transactions') }}
