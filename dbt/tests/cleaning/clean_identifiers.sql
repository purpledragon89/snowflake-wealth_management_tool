-- Each identifier macro rebuilds the standard form from every planted variant and other
-- reasonable ones, and gives NULL only for a value it can't read.
WITH tickers AS (
  SELECT * FROM VALUES
    (' aapl', 'AAPL'), ('AAPL', 'AAPL'), ('BRK.B', 'BRK-B'), ('brk/b', 'BRK-B'), ('BRK-B', 'BRK-B'),
    ('BRK B', 'BRK-B'), ('brk_b', 'BRK-B'), ('$NVDA', 'NVDA'), ('FB', 'FB'),
    ('NOT A TICKER', NULL), ('', NULL)
    AS c (raw, expected)
),
households AS (
  SELECT * FROM VALUES
    ('HH45', 'HH-00045'), ('hh-00045', 'HH-00045'), ('HH-00045', 'HH-00045'), ('HH 045', 'HH-00045'),
    ('HH_000045', 'HH-00045'), ('HH-12345', 'HH-12345'),
    ('HH-123456', NULL), ('XX-00045', NULL), ('HH-', NULL)
    AS c (raw, expected)
),
transactions AS (
  SELECT * FROM VALUES
    ('TR20260908000127', 'TR-20260908-000127'), ('TR-20260908-000127', 'TR-20260908-000127'),
    ('tr-20260908-000127', 'TR-20260908-000127'), ('TR 20260908 000127', 'TR-20260908-000127'),
    ('TR2026090800012', NULL), ('XX20260908000127', NULL)
    AS c (raw, expected)
),
accounts AS (
  SELECT * FROM VALUES
    ('8812', '4471-09', '8812-4471-09'), ('8812', '447109', '8812-4471-09'), ('8812', '4471 09', '8812-4471-09'),
    ('812', '4471-09', '0812-4471-09'), ('8812', '4471-9', NULL), ('88123', '4471-09', NULL)
    AS c (office, account, expected)
),
phones AS (
  SELECT * FROM VALUES
    ('212', '555-0142', '+12125550142'), ('212', '5550142', '+12125550142'), ('(212)', '555 0142', '+12125550142'),
    ('212', '212-555-0142', '+12125550142'), ('', '1-212-555-0142', '+12125550142'),
    ('21', '555-0142', NULL), ('212', '555-014', NULL)
    AS c (area, number, expected)
)
SELECT 'clean_ticker' AS macro, raw, expected, actual
FROM (SELECT raw, expected, {{ clean_ticker('raw') }} AS actual FROM tickers) WHERE actual IS DISTINCT FROM expected
UNION ALL
SELECT 'clean_household_id', raw, expected, actual
FROM (SELECT raw, expected, {{ clean_household_id('raw') }} AS actual FROM households) WHERE actual IS DISTINCT FROM expected
UNION ALL
SELECT 'clean_transaction_id', raw, expected, actual
FROM (SELECT raw, expected, {{ clean_transaction_id('raw') }} AS actual FROM transactions) WHERE actual IS DISTINCT FROM expected
UNION ALL
SELECT 'account_number', office || ' ' || account, expected, actual
FROM (SELECT office, account, expected, {{ account_number('office', 'account') }} AS actual FROM accounts) WHERE actual IS DISTINCT FROM expected
UNION ALL
SELECT 'clean_phone', area || ' ' || number, expected, actual
FROM (SELECT area, number, expected, {{ clean_phone('area', 'number') }} AS actual FROM phones) WHERE actual IS DISTINCT FROM expected
