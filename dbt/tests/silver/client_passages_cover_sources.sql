-- CLIENT_PASSAGES holds every note and call, and each household's latest investment policy
-- statement and no older one, and no call or statement passage runs over 2,000 characters
-- (README, Silver: AI enrichment). Returns IDs only.
{{ config(tags=['ai']) }}
WITH sources AS (
    SELECT 'note' AS kind, note_id AS document_id FROM {{ ref('notes') }}
    UNION ALL SELECT 'call', call_id FROM {{ ref('calls') }}
),

-- Joins, not IN subqueries: an IN subquery with a window fails on a table with a row access policy.
latest_statements AS (
    SELECT DISTINCT file_name
    FROM {{ ref('ips_passages') }}
    QUALIFY DENSE_RANK() OVER (PARTITION BY household_id ORDER BY effective_date DESC, file_version DESC) = 1
),

passages AS (
    SELECT DISTINCT document_type, document_id
    FROM {{ ref('client_passages') }}
)

SELECT s.kind, s.document_id, 'has no passages' AS problem
FROM sources AS s
LEFT JOIN passages AS p
  ON p.document_id = s.document_id AND p.document_type IN ('note', 'email', 'call')
WHERE p.document_id IS NULL

UNION ALL

SELECT 'investment policy statement', l.file_name, 'the latest statement has no passages'
FROM latest_statements AS l
LEFT JOIN passages AS p
  ON p.document_id = l.file_name AND p.document_type = 'investment policy statement'
WHERE p.document_id IS NULL

UNION ALL

SELECT 'investment policy statement', p.document_id, 'a replaced statement still has passages'
FROM passages AS p
LEFT JOIN latest_statements AS l ON l.file_name = p.document_id
WHERE p.document_type = 'investment policy statement'
  AND l.file_name IS NULL

UNION ALL

SELECT document_type, passage_id, 'over 2,000 characters'
FROM {{ ref('client_passages') }}
WHERE document_type IN ('call', 'investment policy statement')
  AND LENGTH(passage_text) > 2000
