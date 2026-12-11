-- CRM branch records, one row per record per file, parsed and cleaned (spec, 4).
SELECT
    raw:branch_id::VARCHAR                                              AS branch_id,
    raw:branch_name::VARCHAR                                            AS branch_name,
    raw:city::VARCHAR                                                   AS city,
    UPPER(TRIM(raw:state::VARCHAR))                                     AS state,
    LOWER(TRIM(raw:op::VARCHAR))                                        AS op,
    {{ utc_to_mountain('raw:updated_at::VARCHAR') }}                    AS updated_at,
    {{ file_columns() }}
FROM {{ source('bronze', 'crm_branches') }}
