-- CRM household records, one row per record per file, parsed and cleaned (spec, 4).
SELECT
    {{ clean_household_id('raw:household_id::VARCHAR') }}               AS household_id,
    raw:household_name::VARCHAR                                         AS household_name,
    raw:primary_advisor_id::VARCHAR                                     AS primary_advisor_id,
    raw:branch_id::VARCHAR                                              AS branch_id,
    UPPER(TRIM(raw:fee_tier::VARCHAR))                                  AS fee_tier,
    LOWER(TRIM(raw:op::VARCHAR))                                        AS op,
    {{ utc_to_mountain('raw:updated_at::VARCHAR') }}                    AS updated_at,
    {{ file_columns() }}
FROM {{ source('bronze', 'crm_households') }}
