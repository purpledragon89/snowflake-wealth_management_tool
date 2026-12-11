-- Recorded client calls, one row per call, parsed (spec, 14). The transcript is the original
-- text, which may hold planted personal data; the redacted copy is added in CALLS.
SELECT
    raw:call_id::VARCHAR                                                AS call_id,
    {{ clean_household_id('raw:household_id::VARCHAR') }}               AS household_id,
    {{ sent('raw:client_id::VARCHAR') }}                                AS client_id,
    raw:advisor_id::VARCHAR                                             AS advisor_id,
    LOWER(TRIM(raw:direction::VARCHAR))                                 AS direction,
    {{ utc_to_mountain('raw:started_at::VARCHAR') }}                    AS started_at,
    raw:duration_seconds::NUMBER                                        AS duration_seconds,
    raw:transcript::VARCHAR                                             AS transcript,
    {{ file_columns() }}
FROM {{ source('bronze', 'phone_calls') }}
