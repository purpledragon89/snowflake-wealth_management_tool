-- Every security the firm holds or quotes, from the universe seed: the S&P 100 on 2026-09-09, one
-- class per company, and the four ETFs (README, Silver). Cash is not a security; positions mark
-- it with is_cash.
SELECT
    ticker,
    cik,
    company_name,
    security_type,
    asset_class,
    sector
FROM {{ ref('universe') }}
