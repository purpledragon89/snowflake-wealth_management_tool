{{ config(
    tags=['ai'],
    materialized='incremental',
    incremental_strategy='append',
    full_refresh=false,
    transient=false,
    snowflake_warehouse='AI_WH',
    post_hook=["{{ redact_known_birth_dates('body_redacted') }}"]
) }}

-- depends_on: {{ ref('clients') }}

{#
  Every CRM note and email, with a redacted copy of its body (README, Silver: AI enrichment).

  - AI_REDACT, then the pattern pass for the formats it might miss, then a post-hook replacing the
    household's dates of birth (macros/redaction.sql). A note is
    at most about 100 words, well inside AI_REDACT's limit.
  - The original body is tagged UNREDACTED_TEXT, so only compliance and the transform service read
    it. Search indexes only the redacted copy.
  - The subject gets the pattern pass only, so a surname in it, such as "Cook Household", stays and
    reaches CLIENT_PASSAGES. Decided 2026-12-10: only the household's own advisors and compliance
    see those passages, through HOUSEHOLD_ROWS, and they already know the name.
  - Each note is redacted once: incremental on note_id, append-only, full refresh disabled.
  - ai_sample: true takes five notes, those with a long run of digits first, which are the ones
    with planted PII, so the sample shows the redaction working (Decision 6).
#}

WITH latest AS (
    SELECT *
    FROM {{ ref('stg_crm__notes') }}
    WHERE {{ only_loaded('crm', 'notes') }}
    QUALIFY ROW_NUMBER() OVER (PARTITION BY note_id ORDER BY _business_date DESC, _file_version DESC) = 1
),

new_notes AS (
    SELECT *
    FROM latest
    {% if is_incremental() %}
    WHERE note_id NOT IN (SELECT note_id FROM {{ this }})
    {% endif %}
    {% if var('ai_sample') %}
    QUALIFY ROW_NUMBER() OVER (ORDER BY REGEXP_LIKE(body, '.*[0-9]{4}.*', 's') DESC, note_id) <= 5
    {% endif %}
)

SELECT
    note_id,
    household_id,
    client_id,
    advisor_id,
    channel,
    {{ redact_patterns('subject') }}        AS subject,
    created_at,
    body,
    {{ redact_text('body') }}               AS body_redacted,
    CURRENT_TIMESTAMP()                     AS redacted_at
FROM new_notes
