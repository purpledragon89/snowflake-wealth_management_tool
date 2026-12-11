-- Each CRM advisor record's latest version (README, Silver). The first CRM file holds every
-- record and later files only the ones that changed. The latest updated_at wins; a delete
-- repeats the full record, so a deleted record keeps its last values with is_active false.
SELECT
    advisor_id,
    first_name,
    last_name,
    branch_id,
    hire_date,
    op <> 'delete'      AS is_active,
    updated_at,
    _business_date      AS changed_on,
    _file_name
FROM {{ ref('stg_crm__advisors') }}
WHERE {{ only_loaded('crm', 'advisors') }}
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY advisor_id
    ORDER BY updated_at DESC, _business_date DESC, _file_version DESC, _file_row_number DESC
) = 1
