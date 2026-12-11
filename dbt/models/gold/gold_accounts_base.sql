{{ config(alias='ACCOUNTS_BASE') }}
-- Each account, open or closed (README, Gold: Views). The account number is masked by the view
-- according to role.
SELECT
    account_number,
    household_id,
    client_id,
    account_type,
    model_portfolio,
    status,
    opened_on,
    IFF(status = 'closed', changed_on, NULL) AS closed_on
FROM {{ ref('accounts') }}
