-- Yahoo's daily prices, parsed and typed, one row per bronze row. Like every staging view, it
-- doesn't join or deduplicate (design plan, Part D). Prices are rounded to four decimals, which
-- removes Yahoo's float noise; text that isn't a number or a date gives NULL, which the
-- not_null tests catch. The close every valuation uses is rounded to the cent, for the odd day
-- Yahoo sends a half-cent last trade; close_as_sent keeps its value, for the test that a
-- ticker's history isn't divided by a split (tests/yahoo_prices_whole_cent.sql).
SELECT
    ticker,
    TRY_TO_DATE(price_date)                  AS price_date,
    {{ yahoo_number('open') }}               AS open,
    {{ yahoo_number('high') }}               AS high,
    {{ yahoo_number('low') }}                AS low,
    {{ yahoo_number('close') }}              AS close_as_sent,
    ROUND({{ yahoo_number('close') }}, 2)    AS close,
    {{ yahoo_number('adj_close') }}          AS adj_close,
    TRY_TO_NUMBER(volume)::NUMBER(38, 0)     AS volume,
    {{ file_business_date('_file_name') }}   AS _business_date,
    {{ file_version('_file_name') }}         AS _file_version,
    _file_name,
    _file_row_number,
    _file_last_modified,
    _loaded_at
FROM {{ source('bronze', 'yahoo_prices') }}
