{{ config(alias='FLAGS') }}
-- Every suspicious-activity flag, with its household and advisor, for the AML officer (README,
-- Governance: Row access). A secure view over silver: AML_FLAGS' AML_ONLY policy decides the
-- rows, so the view shows nothing to any other role, or to the AML officer through an agent.
-- The AML schema is granted only to AML_OFFICER, so no other business role sees it exists.
SELECT
    f.flag_id,
    f.pattern,
    f.status,
    f.detected_on,
    f.window_start,
    f.window_end,
    f.total_amount,
    f.account_number,
    f.household_id,
    h.household_name,
    h.primary_advisor_id,
    h.branch_id
FROM {{ ref('aml_flags') }} AS f
LEFT JOIN {{ ref('households') }} AS h ON h.household_id = f.household_id
