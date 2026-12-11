-- Item 1A (risk factors) and Item 7 (MD&A) of the universe companies' 10-Ks, one row per filing and
-- item, as plain text (design plan, Part B). The listing names items like "PART I, Item 1A";
-- '%Item 7' doesn't match Item 7A. If an item appears twice in a filing, the longer text is kept.
SELECT
    a.cik,
    a.adsh,
    a.filed_date,
    IFF(a.item_number ILIKE '%Item 1A', 'ITEM_1A', 'ITEM_7')  AS item,
    a.item_title,
    a.plaintext_content                                        AS item_text,
    LENGTH(a.plaintext_content)                                AS item_length
FROM {{ source('marketplace', 'sec_corporate_report_item_attributes') }} AS a
JOIN {{ ref('universe') }} AS u ON u.cik = a.cik
WHERE a.form_type = '10-K'
  AND (a.item_number ILIKE '%Item 1A' OR a.item_number ILIKE '%Item 7')
  AND a.filed_date <= (SELECT demo_today FROM {{ ref('demo_today') }})
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY a.adsh, IFF(a.item_number ILIKE '%Item 1A', 'ITEM_1A', 'ITEM_7')
    ORDER BY LENGTH(a.plaintext_content) DESC
) = 1
