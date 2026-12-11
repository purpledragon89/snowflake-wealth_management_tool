-- No universe ticker splits. Corporate actions aren't processed, so a split would double or
-- halve a position's value without any error; the flow stops instead (design plan, Decision 8).
SELECT a.ticker, a.action_date, a.value
FROM {{ ref('stg_yahoo__actions') }} AS a
JOIN {{ ref('universe') }} AS u ON u.ticker = a.ticker
WHERE a.action_type = 'SPLIT'
