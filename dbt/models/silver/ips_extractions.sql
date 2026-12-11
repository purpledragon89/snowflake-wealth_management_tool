{{ config(
    tags=['ai'],
    materialized='incremental',
    incremental_strategy='append',
    full_refresh=false,
    transient=false,
    snowflake_warehouse='AI_WH'
) }}

{#
  AI_EXTRACT's answer for each investment policy statement PDF, as it came back (spec, 9; build
  plan, step 8). IPS_TERMS, a view, reads the terms out of it.

  - Each PDF is sent to the model once: incremental, append-only, full refresh disabled, and a
    permanent table, because rebuilding it would pay for every call again.
  - Only the raw answer is stored. Parsing it is IPS_TERMS' job, so a parsing fix is a change to
    that view and never another call.
  - The household, effective date and version come from the file name, which the firm controls.
  - The model is asked for each percentage exactly as written, so a planted form such as
    "fifty percent" is read by a rule in IPS_TERMS, not by the model.
  - ai_sample: true limits it to the Whitfield statement (Decision 6).
  - The stage name is written out because DIRECTORY() and TO_FILE() need a literal stage.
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

extracted AS (
    SELECT
        f.*,
        AI_EXTRACT(
            file => TO_FILE('@WEALTH.LANDING.DOCS_STAGE', f.file_name),
            responseFormat => {
                'household_id': 'What is the household ID, such as HH-00045?',
                'effective_date': 'What is the effective date of this investment policy statement?',
                'objective': 'What is the investment objective?',
                'risk_profile': 'What is the risk profile, exactly as written?',
                'us_equity': 'What is the target allocation to US equity, exactly as written in the table?',
                'intl_equity': 'What is the target allocation to international equity, exactly as written in the table?',
                'bonds': 'What is the target allocation to bonds, exactly as written in the table?',
                'cash': 'What is the target allocation to cash, exactly as written in the table?',
                'max_position': 'What is the maximum size of a single position, exactly as written?',
                'restrictions': 'What restrictions does the statement place on investments? Answer None if there are none.'
            }
        ) AS extraction
    FROM files AS f
)

SELECT
    file_name,
    household_id,
    effective_date,
    file_version,
    extraction,
    CURRENT_TIMESTAMP() AS extracted_at
FROM extracted
