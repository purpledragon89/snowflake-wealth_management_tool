-- Each day's positions follow from the prior day's plus that day's transactions (spec, 6): for
-- each account and ticker, quantity = prior quantity + buys - sells, and cash = prior cash + the
-- sum of the day's signed amounts. A position missing on either day counts as zero, which covers
-- positions opened, positions closed (their zero rows are dropped) and accounts opened or closed.
-- The first date is the starting point and isn't checked. Returns each break.
WITH dates AS (
    SELECT business_date, LAG(business_date) OVER (ORDER BY business_date) AS prior_date
    FROM (SELECT DISTINCT business_date FROM {{ ref('positions_daily') }})
),

holdings AS (
    SELECT business_date, account_number, ticker, quantity
    FROM {{ ref('positions_daily') }}
),

moves AS (
    SELECT business_date, account_number, ticker,
           SUM(IFF(type = 'BUY', quantity, -quantity)) AS change
    FROM {{ ref('transactions') }}
    WHERE type IN ('BUY', 'SELL')
    GROUP BY business_date, account_number, ticker
    UNION ALL
    SELECT business_date, account_number, 'CASH', SUM(amount)
    FROM {{ ref('transactions') }}
    GROUP BY business_date, account_number
),

keys AS (
    SELECT business_date, account_number, ticker FROM holdings
    UNION
    SELECT d.business_date, h.account_number, h.ticker
    FROM holdings AS h JOIN dates AS d ON d.prior_date = h.business_date
    UNION
    SELECT business_date, account_number, ticker FROM moves
),

checked AS (
    SELECT
        k.business_date,
        k.account_number,
        k.ticker,
        COALESCE(p.quantity, 0) + COALESCE(m.change, 0)    AS expected,
        COALESCE(c.quantity, 0)                            AS actual
    FROM keys AS k
    JOIN dates AS d ON d.business_date = k.business_date AND d.prior_date IS NOT NULL
    LEFT JOIN holdings AS p
      ON p.business_date = d.prior_date AND p.account_number = k.account_number AND p.ticker = k.ticker
    LEFT JOIN holdings AS c
      ON c.business_date = k.business_date AND c.account_number = k.account_number AND c.ticker = k.ticker
    LEFT JOIN moves AS m
      ON m.business_date = k.business_date AND m.account_number = k.account_number AND m.ticker = k.ticker
)

SELECT *, actual - expected AS difference
FROM checked
WHERE ABS(actual - expected) > IFF(ticker = 'CASH', 0.005, 0.00005)
