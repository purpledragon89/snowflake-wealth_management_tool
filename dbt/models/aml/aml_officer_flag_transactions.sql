{{ config(alias='FLAG_TRANSACTIONS') }}
-- The transactions behind each flag, for the AML officer, so the evidence can be traced (README,
-- Data sources: suspicious-activity flags). AML_FLAG_TRANSACTIONS' AML_ONLY policy decides the
-- rows; the transaction details come from silver TRANSACTIONS.
SELECT
    l.flag_id,
    t.transaction_id,
    t.business_date,
    t.traded_at,
    t.account_number,
    t.household_id,
    t.type,
    t.ticker,
    t.amount,
    t.method
FROM {{ ref('aml_flag_transactions') }} AS l
JOIN {{ ref('transactions') }} AS t ON t.transaction_id = l.transaction_id
