-- Period returns compound from the day before (design plan, Part C). For each household and day:
--   (1 + period-to-date return) = (1 + the previous day's) x (1 + the day's return)
-- within the same month, quarter, year, and since the start; and on a period's first day, the
-- period's return is the day's own. This checks every day and every period boundary.
-- (It replaced a check on households with no deposits or withdrawals, which ran on nothing: all
-- 110 have a flow, checked 2026-12-10.) The tolerance allows for floating-point linking.
-- Returns each break.
WITH p AS (
    SELECT
        household_id,
        business_date,
        daily_return,
        month_to_date_return,
        quarter_to_date_return,
        year_to_date_return,
        since_start_return,
        LAG(business_date)          OVER (PARTITION BY household_id ORDER BY business_date) AS prior_date,
        LAG(month_to_date_return)   OVER (PARTITION BY household_id ORDER BY business_date) AS prior_month,
        LAG(quarter_to_date_return) OVER (PARTITION BY household_id ORDER BY business_date) AS prior_quarter,
        LAG(year_to_date_return)    OVER (PARTITION BY household_id ORDER BY business_date) AS prior_year,
        LAG(since_start_return)     OVER (PARTITION BY household_id ORDER BY business_date) AS prior_since_start
    FROM {{ ref('gold_performance_daily_base') }}
),

checks AS (
    {%- for period, column, prior in [
        ('month', 'month_to_date_return', 'prior_month'),
        ('quarter', 'quarter_to_date_return', 'prior_quarter'),
        ('year', 'year_to_date_return', 'prior_year'),
        (none, 'since_start_return', 'prior_since_start')] %}
    {% if not loop.first %}UNION ALL{% endif %}
    SELECT
        household_id,
        business_date,
        '{{ column }}' AS check_name,
        {{ column }} AS got,
        IFF({{ prior }} IS NOT NULL
            {%- if period %} AND DATE_TRUNC('{{ period }}', prior_date) = DATE_TRUNC('{{ period }}', business_date){% endif %},
            (1 + {{ prior }}) * (1 + daily_return) - 1,
            daily_return) AS expected
    FROM p
    WHERE daily_return IS NOT NULL
    {%- endfor %}
)

SELECT household_id, business_date, check_name, got, expected
FROM checks
WHERE got IS NULL
   OR ABS(got - expected) > 1e-9
