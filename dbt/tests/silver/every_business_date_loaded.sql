{{ config(tags=['after_load']) }}
-- Tagged after_load: it reads PRICES_DAILY and tables filled from other sources, so the
-- flow's per-date closes build (record_closes) must skip it; the end-of-run build runs it.
-- Every batch source has a LOADED file for every trading day from the start of the history
-- through the latest date in PRICES_DAILY (design plan, Decision 5). Source freshness can't
-- check this, because each file is generated and loaded in the same run. PRICES_DAILY's own test
-- proves it has every trading day, so its dates are the calendar here. Returns each missing file.
WITH days AS (
    SELECT DISTINCT business_date
    FROM {{ ref('prices_daily') }}
    WHERE business_date >= '{{ var("history_start") }}'::DATE
),

sources (source, entity) AS (
    SELECT * FROM VALUES
        ('crm', 'clients'), ('crm', 'households'), ('crm', 'advisors'), ('crm', 'branches'),
        ('crm', 'notes'), ('phone', 'calls'),
        ('custodian', 'accounts'), ('custodian', 'positions'), ('custodian', 'transactions'),
        ('compliance', 'flags'), ('compliance', 'flag_transactions'),
        ('yahoo', 'prices'), ('yahoo', 'actions')
),

loaded AS (
    SELECT DISTINCT source, entity, business_date
    FROM {{ source('bronze', 'load_audit') }}
    WHERE status = 'LOADED'
)

SELECT d.business_date, s.source, s.entity
FROM days AS d
CROSS JOIN sources AS s
LEFT JOIN loaded AS l
  ON l.source = s.source AND l.entity = s.entity AND l.business_date = d.business_date
WHERE l.business_date IS NULL
