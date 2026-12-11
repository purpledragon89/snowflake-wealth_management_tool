-- POSITIONS_DAILY holds every date the custodian's positions file was loaded for, each from its
-- latest loaded version only, so the restated 2026-08-21 file (v2, delivered with 2026-08-24)
-- replaces v1 once it's in. Returns each date that breaks the rule.
WITH latest AS (
    SELECT business_date, MAX(file_version) AS file_version
    FROM {{ source('bronze', 'load_audit') }}
    WHERE source = 'custodian' AND entity = 'positions' AND status = 'LOADED'
    GROUP BY business_date
),

kept AS (
    SELECT business_date, MIN(_file_version) AS lowest, MAX(_file_version) AS highest
    FROM {{ ref('positions_daily') }}
    GROUP BY business_date
)

SELECT COALESCE(l.business_date, k.business_date) AS business_date,
       l.file_version AS latest_loaded, k.lowest, k.highest
FROM latest AS l
FULL OUTER JOIN kept AS k ON k.business_date = l.business_date
WHERE l.business_date IS NULL
   OR k.business_date IS NULL
   OR k.lowest <> l.file_version
   OR k.highest <> l.file_version
