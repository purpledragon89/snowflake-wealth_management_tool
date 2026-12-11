-- Both conversions land in Mountain Time with the right offset, on each side of the
-- daylight-saving changes of 2026-03-08 and 2026-11-01. On the night of a change, New York
-- moves before Denver does, so 03:30 Eastern on 2026-03-08 is still 00:30 MST. And the hour
-- that repeats on 2026-11-01 comes out as two different offsets.
WITH eastern AS (
  SELECT * FROM VALUES
    ('2026-03-06', '10:03:11',    '2026-03-06 08:03:11 -07:00'),
    ('2026-03-08', '03:30:00',    '2026-03-08 00:30:00 -07:00'),
    ('2026-03-09', '10:03:11',    '2026-03-09 08:03:11 -06:00'),
    ('2026-03-09', '07:00:00',    '2026-03-09 05:00:00 -06:00'),
    ('2026-09-08', '10:03:11',    '2026-09-08 08:03:11 -06:00'),
    ('2026-10-30', '15:59:59',    '2026-10-30 13:59:59 -06:00'),
    ('2026-11-02', '09:30:00',    '2026-11-02 07:30:00 -07:00'),
    ('2026-09-08', '9:30',        '2026-09-08 07:30:00 -06:00'),
    ('2026-09-08', '2:15 PM',     '2026-09-08 12:15:00 -06:00'),
    ('2026-09-08', '2:15:30 p.m.','2026-09-08 12:15:30 -06:00'),
    ('09/08/2026', '10:03:11',    '2026-09-08 08:03:11 -06:00'),
    ('2026-09-08', '25:00:00',    NULL),
    ('2026-09-08', 'noon',        NULL)
    AS c (trade_date, trade_time, expected)
),
utc AS (
  SELECT * FROM VALUES
    ('2026-03-09T06:00:00Z',        '2026-03-09 00:00:00 -06:00'),
    ('2026-09-02T18:49:40Z',        '2026-09-02 12:49:40 -06:00'),
    ('2026-11-01T08:30:00Z',        '2026-11-01 01:30:00 -07:00'),
    ('2026-11-01T07:30:00Z',        '2026-11-01 01:30:00 -06:00'),
    ('2026-09-02 18:49:40',         '2026-09-02 12:49:40 -06:00'),
    ('2026-09-02T18:49:40.250Z',    '2026-09-02 12:49:40 -06:00'),
    ('2026-09-02T14:49:40-04:00',   '2026-09-02 12:49:40 -06:00'),
    ('2026-09-02 14:49:40 -0400',   '2026-09-02 12:49:40 -06:00'),
    ('09/02/2026 18:49',            NULL),
    ('yesterday',                   NULL)
    AS c (raw, expected)
)
SELECT 'eastern_to_mountain' AS macro, trade_date || ' ' || trade_time AS raw, expected, actual
FROM (
  SELECT trade_date, trade_time, expected,
         TO_VARCHAR({{ eastern_to_mountain('trade_date', 'trade_time') }}, 'YYYY-MM-DD HH24:MI:SS TZH:TZM') AS actual
  FROM eastern
)
WHERE actual IS DISTINCT FROM expected
UNION ALL
SELECT 'utc_to_mountain', raw, expected, actual
FROM (
  SELECT raw, expected, TO_VARCHAR({{ utc_to_mountain('raw') }}, 'YYYY-MM-DD HH24:MI:SS TZH:TZM') AS actual
  FROM utc
)
WHERE actual IS DISTINCT FROM expected
