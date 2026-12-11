-- Each universe company's last two 10-Ks in the listing, with the length of Item 1A and Item 7
-- (README, Silver; design plan, Part B). "Two fiscal years" means the two most recent the listing
-- has, because it lags about a quarter. The universe was chosen so that every company's last two
-- 10-Ks have both items over 5,000 characters, which a test checks.
WITH items AS (
    SELECT
        adsh,
        MAX(IFF(item = 'ITEM_1A', item_length, NULL)) AS item_1a_length,
        MAX(IFF(item = 'ITEM_7', item_length, NULL))  AS item_7_length
    FROM {{ ref('stg_marketplace__filing_items') }}
    GROUP BY adsh
)

SELECT
    f.ticker,
    f.cik,
    f.company_name,
    f.adsh,
    f.filed_date,
    f.fiscal_year,
    ROW_NUMBER() OVER (PARTITION BY f.cik ORDER BY f.filed_date DESC, f.adsh DESC) AS recency,
    i.item_1a_length,
    i.item_7_length
FROM {{ ref('stg_marketplace__filings') }} AS f
JOIN items AS i ON i.adsh = f.adsh
QUALIFY recency <= 2
