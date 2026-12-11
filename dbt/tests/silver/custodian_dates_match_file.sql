-- The business date in each custodian positions and transactions row matches its file's date.
-- POSITIONS_DAILY keys on the file's date, so a row from another day would be filed under the
-- wrong one. Returns each row that disagrees.
SELECT 'positions' AS entity, _file_name, _file_row_number, business_date
FROM {{ ref('stg_custodian__positions') }}
WHERE business_date IS DISTINCT FROM _business_date
UNION ALL
SELECT 'transactions', _file_name, _file_row_number, business_date
FROM {{ ref('stg_custodian__transactions') }}
WHERE business_date IS DISTINCT FROM _business_date
