-- Each quarter's fee charged in the transactions equals the fee due from the schedule, to the cent,
-- for every household (README, Gold: Calculations). In the history: the quarters starting
-- 2026-04-01 and 2026-07-01. Returns each household and quarter that disagree.
SELECT household_id, quarter, aum, fee_due, fee_charged, difference
FROM {{ ref('gold_fees_base') }}
WHERE difference <> 0 OR fee_due IS NULL
