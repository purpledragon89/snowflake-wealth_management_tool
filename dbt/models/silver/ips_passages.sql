{{ config(
    tags=['ai'],
    materialized='incremental',
    incremental_strategy='append',
    full_refresh=false,
    transient=false,
    snowflake_warehouse='AI_WH'
) }}

{#
  Each investment policy statement, parsed and split into one passage per section, with a redacted
  copy (README, Silver: AI enrichment; spec, 9).

  - AI_PARSE_DOCUMENT in layout mode keeps the template's section headings as markdown, and
    SPLIT_TEXT_MARKDOWN_HEADER splits at them. A section over 3,000 characters is split further,
    so each piece fits AI_REDACT.
  - Each PDF is parsed once: incremental, append-only, full refresh disabled, permanent. Every
    version is kept, because each was paid for; CLIENT_PASSAGES uses only each household's latest.
  - The original text is tagged UNREDACTED_TEXT. The PDF on the stage stays the original.
  - ai_sample: true limits it to the Whitfield statement (Decision 6).
#}

WITH files AS (
    SELECT
        relative_path                                                                AS file_name,
        REGEXP_SUBSTR(relative_path, 'ips_(HH-[0-9]{5})_', 1, 1, 'e', 1)             AS household_id,
        TRY_TO_DATE(REGEXP_SUBSTR(relative_path, '_([0-9]{4}-[0-9]{2}-[0-9]{2})_v', 1, 1, 'e', 1)) AS effective_date,
        TRY_TO_NUMBER(REGEXP_SUBSTR(relative_path, '_v([0-9]+)[.]pdf$', 1, 1, 'e', 1)) AS file_version
    FROM DIRECTORY(@WEALTH.LANDING.DOCS_STAGE)
    WHERE relative_path LIKE 'ips/%.pdf'
    {% if var('ai_sample') %}
      AND relative_path LIKE 'ips/ips_HH-00045_%'
    {% endif %}
    {% if is_incremental() %}
      AND relative_path NOT IN (SELECT file_name FROM {{ this }})
    {% endif %}
),

parsed AS (
    SELECT
        f.*,
        AI_PARSE_DOCUMENT(TO_FILE('@WEALTH.LANDING.DOCS_STAGE', f.file_name), {'mode': 'LAYOUT'}) AS parsed
    FROM files AS f
),

sections AS (
    SELECT
        p.file_name,
        p.household_id,
        p.effective_date,
        p.file_version,
        s.index                                                                          AS section_index,
        COALESCE(s.value:headers:header_2, s.value:headers:header_1)::VARCHAR             AS heading,
        s.value:chunk::VARCHAR                                                           AS section_text
    FROM parsed AS p,
    LATERAL FLATTEN(INPUT => SNOWFLAKE.CORTEX.SPLIT_TEXT_MARKDOWN_HEADER(
        p.parsed:content::VARCHAR, {'#': 'header_1', '##': 'header_2'}, 3000, 0)) AS s
)

SELECT
    file_name,
    household_id,
    effective_date,
    file_version,
    section_index,
    heading,
    section_text,
    {{ redact_text("COALESCE(heading || '\\n', '') || section_text") }}  AS section_redacted,
    CURRENT_TIMESTAMP()                                                  AS parsed_at
FROM sections
