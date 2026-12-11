{{ config(materialized='incremental', incremental_strategy='append', full_refresh=false) }}

{#
  Each universe ticker's real close, one row per ticker and trading day (design plan, Part D).
  Insert-only: a recorded close never changes, and full refresh is disabled.

  - Only files the load audit marks LOADED count, so a truncated file can't record a close.
  - Each ticker's close comes from the latest loaded version of its date's file.
  - A date is appended only when all of the universe's closes are there, so a date recorded with
    a ticker missing can't happen. record_closes then checks that the date it asked for was
    recorded, because this model skips an incomplete date silently.
  - Any complete date not recorded yet is appended, not only dates after the latest, so a date
    fixed late can still be recorded.
  - through_date stops it at the flow's business date. With none, nothing is recorded.
#}
{% set through_date = var('through_date') %}

WITH loaded_files AS (
    SELECT DISTINCT file_name
    FROM {{ source('bronze', 'load_audit') }}
    WHERE source = 'yahoo' AND entity = 'prices' AND status = 'LOADED'
),

latest AS (
    SELECT p.ticker, p._business_date, p.close
    FROM {{ ref('stg_yahoo__prices') }} AS p
    JOIN loaded_files AS f ON f.file_name = p._file_name
    WHERE p._business_date <= {% if through_date %}'{{ through_date }}'::DATE{% else %}NULL{% endif %}
    QUALIFY ROW_NUMBER() OVER (PARTITION BY p.ticker, p._business_date ORDER BY p._file_version DESC) = 1
),

complete AS (
    SELECT u.ticker, l._business_date AS business_date, l.close
    FROM latest AS l
    JOIN {{ ref('universe') }} AS u ON u.ticker = l.ticker
    WHERE l.close IS NOT NULL
    {% if is_incremental() %}
      AND l._business_date NOT IN (SELECT business_date FROM {{ this }})
    {% endif %}
    QUALIFY COUNT(*) OVER (PARTITION BY l._business_date) = (SELECT COUNT(*) FROM {{ ref('universe') }})
)

SELECT
    ticker,
    business_date,
    close,
    'yahoo'             AS price_source,
    CURRENT_TIMESTAMP() AS recorded_at
FROM complete
