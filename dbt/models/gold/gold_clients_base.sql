{{ config(alias='CLIENTS_BASE') }}
-- Each client's current record (README, Gold: Views). Date of birth and tax ID are masked by the
-- view according to role. Deleted clients are kept, with is_active false.
SELECT
    client_id,
    household_id,
    first_name,
    last_name,
    date_of_birth,
    tax_id,
    email,
    phone,
    risk_profile,
    risk_score,
    risk_assessed_on,
    kyc_status,
    kyc_verified_on,
    advisor_id,
    is_active
FROM {{ ref('clients') }}
