-- Each flagged transaction is a real transaction in the flagged account, inside the flag's window
-- (spec, Planted data-quality problems: compact transaction IDs). Returns each link that isn't.
SELECT l.flag_id, l.transaction_id, f.account_number AS flagged_account, t.account_number AS transaction_account,
       t.business_date, f.window_start, f.window_end
FROM {{ ref('aml_flag_transactions') }} AS l
LEFT JOIN {{ ref('aml_flags') }} AS f ON f.flag_id = l.flag_id
LEFT JOIN {{ ref('transactions') }} AS t ON t.transaction_id = l.transaction_id
WHERE f.flag_id IS NULL
   OR t.transaction_id IS NULL
   OR t.account_number <> f.account_number
   OR t.business_date NOT BETWEEN f.window_start AND f.window_end
