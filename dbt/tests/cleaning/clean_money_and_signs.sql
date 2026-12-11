-- clean_money reads both of the custodian's money formats and other reasonable ones, and
-- signed_amount sets each transaction type's sign whatever sign it arrived with.
WITH money AS (
  SELECT * FROM VALUES
    ('34677.00',      34677.00),
    ('$34,677.00',    34677.00),
    ('-$1,234.50',    -1234.50),
    ('$0.00',         0),
    ('3120.55',       3120.55),
    ('$1,234,567.89', 1234567.89),
    ('-1234.5',       -1234.50),
    ('$12,34.00',     1234.00),
    ('34,677',        34677.00),
    ('(1,234.50)',    -1234.50),
    ('USD 1234.5',    1234.50),
    ('$ 1 234.50',    1234.50),
    ('10.005',        10.01),
    ('abc',           NULL),
    ('',              NULL)
    AS c (raw, expected)
),
signs AS (
  SELECT * FROM VALUES
    ('BUY', 2500.00, -2500.00), ('BUY', -2500.00, -2500.00), ('buy', 2500.00, -2500.00),
    ('WITHDRAWAL', 2500.00, -2500.00), ('FEE', 31.25, -31.25),
    ('SELL', 4535.00, 4535.00), ('SELL', -4535.00, 4535.00),
    ('DIVIDEND', 39.00, 39.00), ('INTEREST', 2.61, 2.61), ('DEPOSIT', 9400.00, 9400.00),
    ('TRANSFER', 10.00, NULL)
    AS c (type, amount, expected)
)
SELECT 'clean_money' AS macro, raw, expected, actual
FROM (SELECT raw, expected, {{ clean_money('raw') }} AS actual FROM money)
WHERE actual IS DISTINCT FROM expected
UNION ALL
SELECT 'signed_amount', type || ' ' || amount, expected, actual
FROM (SELECT type, amount, expected, {{ signed_amount('type', 'amount') }} AS actual FROM signs)
WHERE actual IS DISTINCT FROM expected
