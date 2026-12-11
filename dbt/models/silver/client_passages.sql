{{ config(
    tags=['ai'],
    materialized='incremental',
    incremental_strategy='append',
    transient=false,
    post_hook=["{{ drop_superseded_statement_passages() }}"]
) }}

{#
  Every passage the client documents search indexes, redacted text only (README, Silver: AI
  enrichment): notes and emails, call transcripts, and each household's latest investment policy
  statement. Approved outreach joins it once the review queue exists (the AI layer).

  - About 512 tokens a passage: a note is one passage; a call or a statement section is split at
    about 2,000 characters with 200 of overlap.
  - Each passage carries its household, client, document type and date, so a search can be
    narrowed to one household or one kind of document, and HOUSEHOLD_ROWS filters it by household.
  - Incremental, so the search embeds only new passages: a run appends passages it doesn't have,
    and a post-hook drops a statement's passages once a newer statement replaces it. No AI calls
    here, so a full refresh costs nothing but a re-embed.
#}

-- Each household's latest statement's sections, picked by a window on the sections themselves.
-- (A subquery with a window, inside IN, fails on a table with a row access policy.)
WITH latest_sections AS (
    SELECT *
    FROM {{ ref('ips_passages') }}
    QUALIFY DENSE_RANK() OVER (PARTITION BY household_id ORDER BY effective_date DESC, file_version DESC) = 1
),

notes AS (
    SELECT
        'note:' || note_id                                  AS passage_id,
        household_id,
        client_id,
        IFF(channel LIKE 'email%', 'email', 'note')         AS document_type,
        note_id                                             AS document_id,
        created_at::DATE                                    AS document_date,
        0                                                   AS passage_index,
        COALESCE(subject || '\n', '') || body_redacted      AS passage_text
    FROM {{ ref('notes') }}
),

calls AS (
    SELECT
        'call:' || c.call_id || ':' || p.index,
        c.household_id,
        c.client_id,
        'call',
        c.call_id,
        c.started_at::DATE,
        p.index,
        p.value::VARCHAR
    FROM {{ ref('calls') }} AS c,
    LATERAL FLATTEN(INPUT => SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(c.transcript_redacted, 'none', 2000, 200)) AS p
),

statements AS (
    SELECT
        'statement:' || s.file_name || ':' || s.section_index || ':' || p.index,
        s.household_id,
        NULL,
        'investment policy statement',
        s.file_name,
        s.effective_date,
        s.section_index * 100 + p.index,
        p.value::VARCHAR
    FROM latest_sections AS s,
    LATERAL FLATTEN(INPUT => SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(s.section_redacted, 'none', 2000, 200)) AS p
),

everything AS (
    SELECT * FROM notes
    UNION ALL SELECT * FROM calls
    UNION ALL SELECT * FROM statements
)

SELECT *, CURRENT_TIMESTAMP() AS added_at
FROM everything
{% if is_incremental() %}
WHERE passage_id NOT IN (SELECT passage_id FROM {{ this }})
{% endif %}
