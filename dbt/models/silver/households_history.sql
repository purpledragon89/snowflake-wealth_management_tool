-- Every version of every CRM household record, valid from its updated_at until the next one's
-- (design plan, Decision 2). Built from bronze by macros/crm_history.sql.
{{ crm_history('stg_crm__households', 'households', 'household_id', [
    'household_name', 'primary_advisor_id', 'branch_id', 'fee_tier'
]) }}
