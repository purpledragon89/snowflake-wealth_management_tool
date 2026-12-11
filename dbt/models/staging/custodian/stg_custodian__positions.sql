-- Custodian positions, one row per holding at the end of each business date, cleaned (spec, 6).
-- From 2026-06-02 money arrives as formatted text. Staging keeps zero-quantity rows and every
-- file version; POSITIONS_DAILY drops the zeros and keeps the latest version.
SELECT
    {{ clean_date('business_date') }}                                   AS business_date,
    TRIM(account_number)                                                AS account_number,
    {{ clean_ticker('ticker') }}                                        AS ticker,
    TRY_TO_DECIMAL(REPLACE(TRIM(quantity), ',', ''), 18, 4)             AS quantity,
    {{ clean_money('cost_basis_total') }}                               AS cost_basis_total,
    {{ clean_money('market_value') }}                                   AS market_value,
    {{ file_columns() }}
FROM {{ source('bronze', 'custodian_positions') }}
