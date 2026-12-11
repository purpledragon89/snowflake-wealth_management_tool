-- Every filing passage stays within about 512 tokens, 2,000 characters here, and isn't empty; and
-- every filing in FILINGS has passages for both items; and no passage comes from past an item's
-- first filing_item_max_chars characters, with the flags right (README, Silver; build plan, step 7).
-- Returns each break.
SELECT chunk_id AS problem_key, 'passage over 2,000 characters or empty' AS problem
FROM {{ ref('filing_chunks') }}
WHERE LENGTH(chunk_text) > 2000 OR TRIM(chunk_text) = ''

UNION ALL

SELECT f.adsh || ':' || items.item, 'filing item with no passages'
FROM {{ ref('filings') }} AS f
CROSS JOIN (SELECT 'ITEM_1A' AS item UNION ALL SELECT 'ITEM_7') AS items
LEFT JOIN {{ ref('filing_chunks') }} AS c ON c.adsh = f.adsh AND c.item = items.item
WHERE c.adsh IS NULL

UNION ALL

SELECT f.adsh || ':' || f.item, 'oversized or truncated flag wrong'
FROM (SELECT DISTINCT adsh, item, item_length, item_oversized, item_truncated FROM {{ ref('filing_chunks') }}) AS f
WHERE f.item_oversized <> (f.item_length > {{ var('filing_item_flag_chars') }})
   OR f.item_truncated <> (f.item_length > {{ var('filing_item_max_chars') }})

UNION ALL

-- The 200-character overlap adds about a tenth to the passages' total, so the margin is a fifth.
SELECT adsh || ':' || item, 'passages from past the cap'
FROM {{ ref('filing_chunks') }}
GROUP BY adsh, item
HAVING SUM(LENGTH(chunk_text)) > {{ var('filing_item_max_chars') }} * 1.2
