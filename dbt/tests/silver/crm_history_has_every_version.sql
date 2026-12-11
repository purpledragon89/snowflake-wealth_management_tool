-- Every CRM version in bronze is in the history once: each record at each updated_at, from
-- loaded files, is one row, and the history has nothing else (build plan, step 5). Also, a
-- record's versions arrive in updated_at order: a file never carries a version older than one an
-- earlier file sent, which would make valid_from disagree with what the CRM said when.
-- Returns each break.
WITH sent AS (
    SELECT 'client' AS entity, client_id AS record_id, updated_at, MIN(_business_date) AS first_sent_on
    FROM {{ ref('stg_crm__clients') }}
    WHERE {{ only_loaded('crm', 'clients') }}
    GROUP BY client_id, updated_at
    UNION ALL
    SELECT 'household', household_id, updated_at, MIN(_business_date)
    FROM {{ ref('stg_crm__households') }}
    WHERE {{ only_loaded('crm', 'households') }}
    GROUP BY household_id, updated_at
),

kept AS (
    SELECT 'client' AS entity, client_id AS record_id, valid_from AS updated_at, version_number
    FROM {{ ref('clients_history') }}
    UNION ALL
    SELECT 'household', household_id, valid_from, version_number
    FROM {{ ref('households_history') }}
)

SELECT COALESCE(s.entity, k.entity) AS entity, COALESCE(s.record_id, k.record_id) AS record_id,
       COALESCE(s.updated_at, k.updated_at) AS updated_at,
       IFF(k.record_id IS NULL, 'missing from the history', 'not in bronze') AS problem
FROM sent AS s
FULL OUTER JOIN kept AS k
  ON k.entity = s.entity AND k.record_id = s.record_id AND k.updated_at = s.updated_at
WHERE s.record_id IS NULL OR k.record_id IS NULL

UNION ALL

SELECT entity, record_id, updated_at, 'arrived out of updated_at order'
FROM sent
QUALIFY ROW_NUMBER() OVER (PARTITION BY entity, record_id ORDER BY updated_at)
     <> ROW_NUMBER() OVER (PARTITION BY entity, record_id ORDER BY first_sent_on, updated_at)
