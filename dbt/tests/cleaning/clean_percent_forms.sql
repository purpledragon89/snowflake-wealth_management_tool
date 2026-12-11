-- clean_percent reads each form a policy statement writes, and other reasonable ones, as a
-- number from 0 to 100. A bare number above 1 is ambiguous, so it gives NULL.
WITH cases AS (
  SELECT * FROM VALUES
    ('50%', 50), ('5%', 5), ('100%', 100), ('0%', 0), ('12.5%', 12.5), ('50 %', 50),
    ('50 percent', 50), ('50 pct', 50), ('50 per cent', 50),
    ('0.50', 50), ('0.05', 5), ('1.00', 100), ('0.00', 0), ('.25', 25), ('1', 100), ('0.125', 12.5),
    ('fifty percent', 50), ('Twenty-five percent', 25), ('Fifty-Five Percent', 55), ('twenty five %', 25),
    ('one hundred percent', 100), ('zero percent', 0),
    ('50', NULL), ('1.50', NULL), ('150%', NULL), ('lots', NULL), ('fifty', NULL)
    AS c (raw, expected)
)
SELECT raw, expected, actual
FROM (SELECT raw, expected, {{ clean_percent('raw') }} AS actual FROM cases)
WHERE actual IS DISTINCT FROM expected
