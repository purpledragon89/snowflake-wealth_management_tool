-- Every price row's own date is the business date in its file's name, which catches a file
-- written under the wrong date.
SELECT ticker, price_date, _business_date, _file_name
FROM {{ ref('stg_yahoo__prices') }}
WHERE price_date IS DISTINCT FROM _business_date
