{{ config(alias='FEES_BASE') }}

{#
  Each household's quarterly fee: what was due and what was charged (README, Gold: Calculations).
  The same rule the generator charges by (wealth_pipeline.fees and the ledger):

  - A quarter's fee is charged on its first trading day, on the household's assets at the
    previous close: every account's holdings at that close, cash included.
  - Accounts on their way out don't count: one that closes on the fee day, or was emptied the day
    before and closes the next. In the custodian's accounts file, both show as closed on the fee
    day or the next trading day.
  - Each tier's annual rate applies to the part of the assets inside it; a quarter is a fourth,
    rounded to the cent.
  - Charged is the sum of the household's FEE transactions that day, as a positive number.

  A full outer join keeps a charge with no fee due, and a fee due with no charge, so the test
  sees both.
#}

WITH dates AS (
    SELECT
        business_date,
        LAG(business_date) OVER (ORDER BY business_date)  AS prior_date,
        LEAD(business_date) OVER (ORDER BY business_date) AS next_date
    FROM (SELECT DISTINCT business_date FROM {{ ref('prices_daily') }})
),

fee_days AS (
    SELECT *
    FROM dates
    WHERE prior_date IS NOT NULL
      AND MONTH(business_date) IN (1, 4, 7, 10)
      AND MONTH(prior_date) <> MONTH(business_date)
),

leaving AS (
    SELECT account_number, changed_on AS closed_on
    FROM {{ ref('accounts') }}
    WHERE status = 'closed'
),

assets AS (
    SELECT d.business_date AS quarter_start, d.prior_date AS aum_date, h.household_id, SUM(h.market_value) AS aum
    FROM fee_days AS d
    JOIN {{ ref('gold_holdings_daily_base') }} AS h ON h.business_date = d.prior_date
    LEFT JOIN leaving AS l
      ON l.account_number = h.account_number
     AND (l.closed_on = d.business_date OR l.closed_on = d.next_date)
    WHERE l.account_number IS NULL
    GROUP BY d.business_date, d.prior_date, h.household_id
    HAVING SUM(h.market_value) > 0
),

due AS (
    SELECT
        a.quarter_start,
        a.aum_date,
        a.household_id,
        a.aum,
        MAX_BY(f.tier, IFF(a.aum >= f.aum_from, f.aum_from, NULL))  AS fee_tier,
        SUM(IFF(a.aum > f.aum_from,
                (LEAST(a.aum, COALESCE(f.aum_to, a.aum)) - f.aum_from) * f.annual_fee_rate,
                0))                                                  AS annual_fee
    FROM assets AS a
    CROSS JOIN {{ ref('fee_schedule') }} AS f
    GROUP BY a.quarter_start, a.aum_date, a.household_id, a.aum
),

charged AS (
    SELECT business_date, household_id, -SUM(amount) AS fee_charged
    FROM {{ ref('gold_transactions_base') }}
    WHERE type = 'FEE'
    GROUP BY business_date, household_id
)

SELECT
    COALESCE(d.household_id, c.household_id)                              AS household_id,
    COALESCE(d.quarter_start, c.business_date)                            AS quarter_start,
    YEAR(COALESCE(d.quarter_start, c.business_date)) || '-Q'
        || QUARTER(COALESCE(d.quarter_start, c.business_date))            AS quarter,
    d.aum_date,
    d.aum,
    d.fee_tier,
    hh.fee_tier                                                           AS crm_fee_tier,
    d.annual_fee,
    ROUND(d.annual_fee / 4, 2)                                            AS fee_due,
    COALESCE(c.fee_charged, 0)                                            AS fee_charged,
    COALESCE(c.fee_charged, 0) - COALESCE(ROUND(d.annual_fee / 4, 2), 0)  AS difference
FROM due AS d
FULL OUTER JOIN charged AS c
  ON c.household_id = d.household_id AND c.business_date = d.quarter_start
LEFT JOIN {{ ref('households') }} AS hh
  ON hh.household_id = COALESCE(d.household_id, c.household_id)
