-- CRM client records, one row per record per file, parsed and cleaned (spec, 4). The first
-- file holds every client and later files only those that changed, marked upsert or delete.
-- Staging doesn't join or deduplicate; CLIENTS keeps the latest version and CLIENTS_HISTORY
-- every one.
SELECT
    raw:client_id::VARCHAR                                              AS client_id,
    {{ clean_household_id('raw:household_id::VARCHAR') }}               AS household_id,
    raw:first_name::VARCHAR                                             AS first_name,
    raw:last_name::VARCHAR                                              AS last_name,
    {{ clean_date('raw:dob::VARCHAR') }}                                AS date_of_birth,
    raw:tax_id::VARCHAR                                                 AS tax_id,
    LOWER(TRIM(raw:email::VARCHAR))                                     AS email,
    {{ clean_phone('raw:phone_area_code::VARCHAR', 'raw:phone_number::VARCHAR') }} AS phone,
    LOWER(TRIM(raw:tax_filing_status::VARCHAR))                         AS tax_filing_status,
    raw:risk_tolerance.score::NUMBER                                    AS risk_score,
    {{ clean_label('risk_profile', 'raw:risk_tolerance.profile::VARCHAR') }} AS risk_profile,
    {{ clean_date('raw:risk_tolerance.assessed_on::VARCHAR') }}         AS risk_assessed_on,
    raw:beneficiaries                                                   AS beneficiaries,
    LOWER(TRIM(raw:kyc.status::VARCHAR))                                AS kyc_status,
    {{ clean_date('raw:kyc.verified_on::VARCHAR') }}                    AS kyc_verified_on,
    raw:advisor_id::VARCHAR                                             AS advisor_id,
    LOWER(TRIM(raw:op::VARCHAR))                                        AS op,
    {{ utc_to_mountain('raw:updated_at::VARCHAR') }}                    AS updated_at,
    {{ file_columns() }}
FROM {{ source('bronze', 'crm_clients') }}
