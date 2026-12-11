-- Yahoo's dividends, splits and fund capital gains, parsed and typed, one row per bronze row.
-- Each file holds the ten trading days through its date, so an action appears in up to ten
-- files; _business_date is the day it was seen. Values keep six decimals, because some fund
-- distributions are quoted to more than four.
SELECT
    ticker,
    TRY_TO_DATE(action_date)                 AS action_date,
    action_type,
    {{ yahoo_number('value', 6) }}           AS value,
    {{ file_business_date('_file_name') }}   AS _business_date,
    {{ file_version('_file_name') }}         AS _file_version,
    _file_name,
    _file_row_number,
    _file_last_modified,
    _loaded_at
FROM {{ source('bronze', 'yahoo_actions') }}
