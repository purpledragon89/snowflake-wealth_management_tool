-- Custodian accounts, one row per account per file, cleaned (spec, 5). A few rows send the
-- household ID as HH45 or hh-00045. A joint or trust account has no single client.
SELECT
    TRIM(account_number)                                                AS account_number,
    TRIM(custodian_id)                                                  AS custodian_id,
    {{ clean_household_id('household_id') }}                            AS household_id,
    {{ sent('client_id') }}                                             AS client_id,
    UPPER(TRIM(account_type))                                           AS account_type,
    {{ clean_date('opened_on') }}                                       AS opened_on,
    {{ clean_label('risk_profile', 'model_portfolio') }}                AS model_portfolio,
    LOWER(TRIM(status))                                                 AS status,
    {{ utc_to_mountain('updated_at') }}                                 AS updated_at,
    {{ file_columns() }}
FROM {{ source('bronze', 'custodian_accounts') }}
