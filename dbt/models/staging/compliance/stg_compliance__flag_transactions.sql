-- The transactions behind each flag, one row per pair per file (spec, 11). About a third of the
-- links send the transaction ID without its dashes. The bronze table carries AML_ONLY.
SELECT
    TRIM(flag_id)                                                       AS flag_id,
    {{ clean_transaction_id('transaction_id') }}                        AS transaction_id,
    {{ file_columns() }}
FROM {{ source('bronze', 'compliance_flag_transactions') }}
