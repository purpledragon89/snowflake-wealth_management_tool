-- Each CRM client record's latest version (README, Silver). The first CRM file holds every
-- client and later files only the ones that changed. The latest updated_at wins; a delete
-- repeats the full record, so a deleted client keeps its last values with is_active false.
-- CLIENTS_HISTORY keeps every version.
SELECT
    client_id,
    household_id,
    first_name,
    last_name,
    date_of_birth,
    tax_id,
    email,
    phone,
    tax_filing_status,
    risk_score,
    risk_profile,
    risk_assessed_on,
    beneficiaries,
    kyc_status,
    kyc_verified_on,
    advisor_id,
    op <> 'delete'      AS is_active,
    updated_at,
    _business_date      AS changed_on,
    _file_name
FROM {{ ref('stg_crm__clients') }}
WHERE {{ only_loaded('crm', 'clients') }}
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY client_id
    ORDER BY updated_at DESC, _business_date DESC, _file_version DESC, _file_row_number DESC
) = 1
