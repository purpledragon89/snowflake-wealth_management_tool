-- Suspicious-activity flags, one row per flag per file, cleaned (spec, 11). The bronze table
-- carries AML_ONLY, so this view shows rows only to the roles that policy allows.
SELECT
    TRIM(flag_id)                                                       AS flag_id,
    TRIM(account_number)                                                AS account_number,
    {{ clean_household_id('household_id') }}                            AS household_id,
    UPPER(TRIM(pattern))                                                AS pattern,
    {{ clean_date('detected_on') }}                                     AS detected_on,
    {{ clean_date('window_start') }}                                    AS window_start,
    {{ clean_date('window_end') }}                                      AS window_end,
    {{ clean_money('total_amount') }}                                   AS total_amount,
    UPPER(TRIM(status))                                                 AS status,
    {{ file_columns() }}
FROM {{ source('bronze', 'compliance_flags') }}
