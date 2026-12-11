{{ config(alias='HOUSEHOLDS_BASE') }}

{#
  Each household, with its advisor, branch, risk profile, concentration limit and latest assets
  (README, Gold: Views).

  - Risk profile: the CRM records it on each client, not the household. The household's is its
    active clients' profile; if they ever disagreed, the most conservative one, and a test flags it.
  - Concentration limit: the latest investment policy statement in effect on the latest business
    date, otherwise the firm-wide default (var concentration_limit_default_pct), with limit_source
    saying which.
  - AUM: the household's market value at the latest business date in HOLDINGS_DAILY.
#}

WITH as_of AS (
    SELECT MAX(business_date) AS business_date
    FROM {{ ref('gold_holdings_daily_base') }}
),

profiles AS (
    SELECT
        household_id,
        MIN_BY(risk_profile, CASE risk_profile
            WHEN 'CONSERVATIVE' THEN 1 WHEN 'MODERATE' THEN 2 WHEN 'MODERATE_GROWTH' THEN 3
            WHEN 'GROWTH' THEN 4 WHEN 'AGGRESSIVE' THEN 5 END)     AS risk_profile,
        COUNT(DISTINCT risk_profile)                               AS client_risk_profiles
    FROM {{ ref('clients') }}
    WHERE is_active
    GROUP BY household_id
),

statements AS (
    SELECT t.household_id, t.file_name, t.effective_date, t.max_position_pct
    FROM {{ ref('ips_terms') }} AS t
    CROSS JOIN as_of
    WHERE t.effective_date <= as_of.business_date
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY t.household_id ORDER BY t.effective_date DESC, t.file_version DESC
    ) = 1
),

assets AS (
    SELECT h.household_id, SUM(h.market_value) AS aum
    FROM {{ ref('gold_holdings_daily_base') }} AS h
    JOIN as_of ON as_of.business_date = h.business_date
    GROUP BY h.household_id
)

SELECT
    h.household_id,
    h.household_name,
    h.primary_advisor_id,
    a.first_name || ' ' || a.last_name                                   AS primary_advisor_name,
    h.branch_id,
    b.branch_name,
    p.risk_profile,
    p.client_risk_profiles,
    h.fee_tier,
    COALESCE(s.max_position_pct, {{ var('concentration_limit_default_pct') }}) AS concentration_limit_pct,
    IFF(s.household_id IS NULL, 'firm default', 'investment policy statement') AS limit_source,
    s.effective_date                                                     AS statement_effective_date,
    s.file_name                                                          AS statement_file_name,
    COALESCE(x.aum, 0)                                                   AS aum,
    as_of.business_date                                                  AS aum_as_of,
    h.is_active
FROM {{ ref('households') }} AS h
CROSS JOIN as_of
LEFT JOIN {{ ref('advisors') }} AS a ON a.advisor_id = h.primary_advisor_id
LEFT JOIN {{ ref('branches') }} AS b ON b.branch_id = h.branch_id
LEFT JOIN profiles AS p ON p.household_id = h.household_id
LEFT JOIN statements AS s ON s.household_id = h.household_id
LEFT JOIN assets AS x ON x.household_id = h.household_id
