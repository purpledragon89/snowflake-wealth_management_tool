-- Each custodian account's latest record (spec, 5). The first file holds every open account and
-- later files only the accounts opened or closed that day. The latest file wins, then the
-- latest updated_at (spec, Keys and deduplication).
SELECT
    account_number,
    custodian_id,
    household_id,
    client_id,
    account_type,
    opened_on,
    model_portfolio,
    status,
    updated_at,
    _business_date      AS changed_on,
    _file_name
FROM {{ ref('stg_custodian__accounts') }}
WHERE {{ only_loaded('custodian', 'accounts') }}
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY account_number
    ORDER BY _business_date DESC, _file_version DESC, updated_at DESC, _file_row_number DESC
) = 1
