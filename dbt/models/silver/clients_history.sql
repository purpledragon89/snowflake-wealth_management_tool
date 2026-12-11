-- Every version of every CRM client record, valid from its updated_at until the next one's, so
-- gold can judge a trade against the risk profile in force when it was made (design plan,
-- Decision 2). Built from bronze by macros/crm_history.sql.
{{ crm_history('stg_crm__clients', 'clients', 'client_id', [
    'household_id', 'first_name', 'last_name', 'date_of_birth', 'tax_id', 'email', 'phone',
    'tax_filing_status', 'risk_score', 'risk_profile', 'risk_assessed_on', 'beneficiaries',
    'kyc_status', 'kyc_verified_on', 'advisor_id'
]) }}
