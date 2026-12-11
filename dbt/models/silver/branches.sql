-- Each CRM branch record's latest version (README, Silver). The first CRM file holds every
-- record and later files only the ones that changed. The latest updated_at wins; a delete
-- repeats the full record, so a deleted record keeps its last values with is_active false.
SELECT
    branch_id,
    branch_name,
    city,
    state,
    op <> 'delete'      AS is_active,
    updated_at,
    _business_date      AS changed_on,
    _file_name
FROM {{ ref('stg_crm__branches') }}
WHERE {{ only_loaded('crm', 'branches') }}
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY branch_id
    ORDER BY updated_at DESC, _business_date DESC, _file_version DESC, _file_row_number DESC
) = 1
