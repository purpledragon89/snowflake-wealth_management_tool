-- The universe companies' 10-K filings in the free Marketplace listing, one row per filing
-- (design plan, Part B). Read in place; only the transform service can read the listing. Filings
-- after the demo's today aren't in the listing yet, and the filter keeps it so.
SELECT
    u.ticker,
    i.cik,
    i.company_name,
    i.adsh,
    i.filed_date,
    i.fiscal_year,
    i.fiscal_period,
    i.form_type
FROM {{ source('marketplace', 'sec_corporate_report_index') }} AS i
JOIN {{ ref('universe') }} AS u ON u.cik = i.cik
WHERE i.form_type = '10-K'
  AND i.filed_date <= (SELECT demo_today FROM {{ ref('demo_today') }})
QUALIFY ROW_NUMBER() OVER (PARTITION BY i.adsh ORDER BY i.filed_date DESC) = 1
