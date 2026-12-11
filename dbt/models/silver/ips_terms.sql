{{ config(tags=['ai'], materialized='view') }}

{#
  The terms of each investment policy statement, read from IPS_EXTRACTIONS' stored AI_EXTRACT
  answers (spec, 9; build plan, step 8). A view: changing how an answer is read costs no AI call.
  Gold's HOUSEHOLDS and ALLOCATION read it.

  - The model is asked for each value exactly as written, and the rules here standardize it:
    clean_percent for the allocation, which the PDFs write in planted forms such as "fifty percent".
  - The concentration limit comes back as the PDF's phrase, such as "10% of household assets"
    (seen in the sample, 2026-12-10), so its percentage is taken from the phrase first.
  - The model's reading of the household and date is kept; a test checks it against the file name.
#}

SELECT
    file_name,
    household_id,
    effective_date,
    file_version,
    extraction:response:household_id::VARCHAR                                AS extracted_household_id,
    {{ clean_date("extraction:response:effective_date::VARCHAR") }}          AS extracted_effective_date,
    extraction:response:objective::VARCHAR                                   AS objective,
    {{ clean_label('risk_profile', "extraction:response:risk_profile::VARCHAR") }} AS risk_profile,
    {{ clean_percent("extraction:response:us_equity::VARCHAR") }}            AS target_us_equity_pct,
    {{ clean_percent("extraction:response:intl_equity::VARCHAR") }}          AS target_intl_equity_pct,
    {{ clean_percent("extraction:response:bonds::VARCHAR") }}                AS target_bonds_pct,
    {{ clean_percent("extraction:response:cash::VARCHAR") }}                 AS target_cash_pct,
    COALESCE(
        {{ clean_percent("REGEXP_SUBSTR(extraction:response:max_position::VARCHAR, '[0-9]+([.][0-9]+)? *(%|percent)', 1, 1, 'i')") }},
        {{ clean_percent("extraction:response:max_position::VARCHAR") }}
    )                                                                        AS max_position_pct,
    NULLIF(extraction:response:restrictions::VARCHAR, 'None')                AS restrictions,
    extraction                                                               AS raw_extraction,
    extracted_at
FROM {{ ref('ips_extractions') }}
