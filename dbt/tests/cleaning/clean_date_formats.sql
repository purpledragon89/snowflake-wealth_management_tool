-- clean_date reads the CRM's three formats and other reasonable ones, and gives NULL only for
-- text that isn't a date.
WITH cases AS (
  SELECT * FROM VALUES
    ('2026-09-08',            '2026-09-08'::DATE),
    ('09/08/2026',            '2026-09-08'::DATE),
    ('Sep 8, 2026',           '2026-09-08'::DATE),
    ('Sep 18, 2026',          '2026-09-18'::DATE),
    ('Dec 7, 2026',           '2026-12-07'::DATE),
    (' 1961-04-09 ',          '1961-04-09'::DATE),
    ('04/09/1961',            '1961-04-09'::DATE),
    ('Apr 9, 1961',           '1961-04-09'::DATE),
    ('9/8/2026',              '2026-09-08'::DATE),
    ('09-08-2026',            '2026-09-08'::DATE),
    ('2026/9/8',              '2026-09-08'::DATE),
    ('2026-09-08T06:00:00Z',  '2026-09-08'::DATE),
    ('September 8, 2026',     '2026-09-08'::DATE),
    ('Sept. 8 2026',          '2026-09-08'::DATE),
    ('sep 8th, 2026',         '2026-09-08'::DATE),
    ('8 Sep 2026',            '2026-09-08'::DATE),
    ('2026-13-01',            NULL::DATE),
    ('02/30/2026',            NULL::DATE),
    ('Smarch 8, 2026',        NULL::DATE),
    ('next Tuesday',          NULL::DATE),
    ('',                      NULL::DATE)
    AS c (raw, expected)
)
SELECT raw, expected, actual
FROM (SELECT raw, expected, {{ clean_date('raw') }} AS actual FROM cases)
WHERE actual IS DISTINCT FROM expected
