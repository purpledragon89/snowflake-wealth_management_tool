-- Each statement's extracted terms hold together (spec, 9): the target allocation adds up to 100,
-- the model read the same household and effective date the file name gives, and the Whitfield
-- statement's limit is the 10% the generator wrote. Returns each statement that breaks a rule.
{{ config(tags=['ai']) }}
SELECT
    file_name,
    target_us_equity_pct + target_intl_equity_pct + target_bonds_pct + target_cash_pct AS allocation_total,
    extracted_household_id,
    extracted_effective_date,
    max_position_pct
FROM {{ ref('ips_terms') }}
WHERE ABS(target_us_equity_pct + target_intl_equity_pct + target_bonds_pct + target_cash_pct - 100) > 0.01
   OR extracted_household_id IS DISTINCT FROM household_id
   OR extracted_effective_date IS DISTINCT FROM effective_date
   OR (household_id = 'HH-00045' AND effective_date = '2026-03-02' AND max_position_pct <> 10)
