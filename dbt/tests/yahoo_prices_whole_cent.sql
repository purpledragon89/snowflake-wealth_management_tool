-- No ticker has closes off a whole cent on two or more days (design plan, Decisions 7 and 8).
-- Yahoo divides a ticker's whole history by a split's ratio, so a split after the window, before
-- the download, shows as closes off the cent on most days, such as 588.73 / 8 = 73.59125. One such
-- day is a quirk, such as a half-cent last trade, and staging rounds it to the cent.
SELECT ticker, COUNT(*) AS days_off_a_cent, MIN(_business_date) AS first_day, MAX(_business_date) AS last_day
FROM {{ ref('stg_yahoo__prices') }}
WHERE ABS(close_as_sent - ROUND(close_as_sent, 2)) > 0.0001
GROUP BY ticker
HAVING COUNT(*) >= 2
