{{ config(
    tags=['ai'],
    materialized='incremental',
    incremental_strategy='append',
    full_refresh=false,
    transient=false,
    snowflake_warehouse='AI_WH',
    post_hook=["{{ redact_known_birth_dates('transcript_redacted') }}"]
) }}

-- depends_on: {{ ref('clients') }}

{#
  Every recorded call, with its client, household, advisor, direction, start and length, and the
  original and a redacted transcript (README, Silver: AI enrichment).

  - Transcripts run to about 1,100 words, more than AI_REDACT returns in one call (1,024 output
    tokens), so each is cut at line breaks into pieces of about 2,000 characters, each piece
    redacted, and the pieces joined back in order. A line is never cut, so a value on one line is
    always seen whole.
  - Then the pattern pass and the dates-of-birth post-hook, as for notes. The original is tagged UNREDACTED_TEXT.
  - Each call is redacted once: incremental on call_id, append-only, full refresh disabled.
  - ai_sample: true takes five calls, those with a long run of digits first (Decision 6).
#}

WITH latest AS (
    SELECT *
    FROM {{ ref('stg_phone__calls') }}
    WHERE {{ only_loaded('phone', 'calls') }}
    QUALIFY ROW_NUMBER() OVER (PARTITION BY call_id ORDER BY _business_date DESC, _file_version DESC) = 1
),

new_calls AS (
    SELECT *
    FROM latest
    {% if is_incremental() %}
    WHERE call_id NOT IN (SELECT call_id FROM {{ this }})
    {% endif %}
    {% if var('ai_sample') %}
    QUALIFY ROW_NUMBER() OVER (ORDER BY REGEXP_LIKE(transcript, '.*[0-9]{4}.*', 's') DESC, call_id) <= 5
    {% endif %}
),

lines AS (
    SELECT c.call_id, l.index AS line_index, l.value::VARCHAR AS line
    FROM new_calls AS c,
    LATERAL SPLIT_TO_TABLE(c.transcript, '\n') AS l
),

pieces AS (
    SELECT
        call_id,
        line_index,
        line,
        FLOOR(SUM(LENGTH(line) + 1) OVER (
            PARTITION BY call_id ORDER BY line_index ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING
        ) / 2000)                                                   AS piece
    FROM lines
),

piece_text AS (
    SELECT call_id, COALESCE(piece, 0) AS piece, LISTAGG(line, '\n') WITHIN GROUP (ORDER BY line_index) AS text
    FROM pieces
    GROUP BY call_id, COALESCE(piece, 0)
),

redacted AS (
    SELECT call_id, piece, {{ redact_text('text') }} AS text
    FROM piece_text
),

joined AS (
    SELECT call_id, LISTAGG(text, '\n') WITHIN GROUP (ORDER BY piece) AS transcript_redacted, COUNT(*) AS pieces
    FROM redacted
    GROUP BY call_id
)

SELECT
    c.call_id,
    c.household_id,
    c.client_id,
    c.advisor_id,
    c.direction,
    c.started_at,
    c.duration_seconds,
    c.transcript,
    j.transcript_redacted,
    j.pieces                AS redaction_pieces,
    CURRENT_TIMESTAMP()     AS redacted_at
FROM new_calls AS c
JOIN joined AS j ON j.call_id = c.call_id
