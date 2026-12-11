-- CRM notes and emails, one row per note, parsed (spec, 10). The body is the original text,
-- which may hold planted personal data; the redacted copy is added in NOTES, because AI_REDACT
-- runs once per row in an incremental model, not in a view.
SELECT
    raw:note_id::VARCHAR                                                AS note_id,
    {{ clean_household_id('raw:household_id::VARCHAR') }}               AS household_id,
    {{ sent('raw:client_id::VARCHAR') }}                                AS client_id,
    raw:advisor_id::VARCHAR                                             AS advisor_id,
    LOWER(TRIM(raw:channel::VARCHAR))                                   AS channel,
    raw:subject::VARCHAR                                                AS subject,
    {{ utc_to_mountain('raw:created_at::VARCHAR') }}                    AS created_at,
    raw:body::VARCHAR                                                   AS body,
    {{ file_columns() }}
FROM {{ source('bronze', 'crm_notes') }}
