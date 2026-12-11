{{ config(alias='KYC') }}
-- Each client's KYC record, for the AML officer: identity, tax ID and date of birth, KYC status
-- (README, Roles: the AML officer reads KYC and AML records unmasked). Over silver CLIENTS, so its
-- household policy and PII masking apply: the AML officer's firm scope sees every household, and
-- the masking functions show the AML officer tax IDs and dates of birth. No holdings, notes or
-- performance, which the AML officer doesn't see.
SELECT
    client_id,
    household_id,
    first_name,
    last_name,
    date_of_birth,
    tax_id,
    kyc_status,
    kyc_verified_on,
    is_active
FROM {{ ref('clients') }}
