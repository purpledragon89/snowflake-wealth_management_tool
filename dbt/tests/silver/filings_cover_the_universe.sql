-- Every company in the universe has two 10-Ks in FILINGS, each with Item 1A and Item 7 over 5,000
-- characters, the rule the universe was chosen by (plan-step2, Part G). Returns each company that
-- breaks it. An item over a million characters is flagged, not failed: filing_items_oversized.
SELECT
    u.ticker,
    COUNT(f.adsh)                                                         AS filings,
    MIN(LEAST(COALESCE(f.item_1a_length, 0), COALESCE(f.item_7_length, 0))) AS shortest_item
FROM {{ ref('universe') }} AS u
LEFT JOIN {{ ref('filings') }} AS f ON f.cik = u.cik
WHERE u.security_type = 'EQUITY'
GROUP BY u.ticker
HAVING COUNT(f.adsh) <> 2
    OR MIN(LEAST(COALESCE(f.item_1a_length, 0), COALESCE(f.item_7_length, 0))) <= 5000
