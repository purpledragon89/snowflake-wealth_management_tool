-- CRM advisor records, one row per record per file, parsed and cleaned (spec, 4).
SELECT
    raw:advisor_id::VARCHAR                                             AS advisor_id,
    raw:first_name::VARCHAR                                             AS first_name,
    raw:last_name::VARCHAR                                              AS last_name,
    raw:branch_id::VARCHAR                                              AS branch_id,
    {{ clean_date('raw:hire_date::VARCHAR') }}                          AS hire_date,
    LOWER(TRIM(raw:op::VARCHAR))                                        AS op,
    {{ utc_to_mountain('raw:updated_at::VARCHAR') }}                    AS updated_at,
    {{ file_columns() }}
FROM {{ source('bronze', 'crm_advisors') }}
