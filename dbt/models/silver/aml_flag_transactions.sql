-- The transactions behind each flag, one row per flag and transaction (spec, 11). Staging has
-- restored the compact transaction IDs. Carries AML_ONLY on flag_id, like AML_FLAGS.
SELECT
    flag_id,
    transaction_id,
    _business_date      AS changed_on,
    _file_name
FROM {{ ref('stg_compliance__flag_transactions') }}
WHERE {{ only_loaded('compliance', 'flag_transactions') }}
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY flag_id, transaction_id
    ORDER BY _business_date DESC, _file_version DESC, _file_row_number DESC
) = 1
