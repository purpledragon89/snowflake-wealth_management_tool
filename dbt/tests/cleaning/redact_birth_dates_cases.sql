-- redact_birth_dates finds a date of birth, 1966-06-11 here, in every common form, and leaves other
-- dates, amounts and partial dates alone (macros/redaction.sql). No AI call: this runs on the
-- transform warehouse.
WITH cases AS (
  SELECT * FROM VALUES
    ('born 6/11/1966.',                 'born [DATE_OF_BIRTH].'),
    ('born 06/11/1966',                 'born [DATE_OF_BIRTH]'),
    ('dob: 06-11-66',                   'dob: [DATE_OF_BIRTH]'),
    ('06.11.1966',                      '[DATE_OF_BIRTH]'),
    ('it''s 6 11 1966, yes',            'it''s [DATE_OF_BIRTH], yes'),
    ('11/06/1966',                      '[DATE_OF_BIRTH]'),
    ('11.6.66',                         '[DATE_OF_BIRTH]'),
    ('1966-06-11',                      '[DATE_OF_BIRTH]'),
    ('1966/6/11',                       '[DATE_OF_BIRTH]'),
    ('06111966',                        '[DATE_OF_BIRTH]'),
    ('19660611',                        '[DATE_OF_BIRTH]'),
    ('June 11, 1966 They said',         '[DATE_OF_BIRTH] They said'),
    ('june 11 1966',                    '[DATE_OF_BIRTH]'),
    ('JUNE 11, 1966',                   '[DATE_OF_BIRTH]'),
    ('Jun 11, 1966',                    '[DATE_OF_BIRTH]'),
    ('Jun. 11th, ''66',                 '[DATE_OF_BIRTH]'),
    ('11 June 1966',                    '[DATE_OF_BIRTH]'),
    ('11th June, 1966',                 '[DATE_OF_BIRTH]'),
    ('the 11th of June, 1966',          'the [DATE_OF_BIRTH]'),
    ('06/11/1966 and June 11, 1966',    '[DATE_OF_BIRTH] and [DATE_OF_BIRTH]'),
    ('June 11, 2026',                   'June 11, 2026'),
    ('06/11/2026',                      '06/11/2026'),
    ('June 12, 1966',                   'June 12, 1966'),
    ('June 1, 1966',                    'June 1, 1966'),
    ('June 1966',                       'June 1966'),
    ('in 1966',                         'in 1966'),
    ('$61,166 and 1,966 shares',        '$61,166 and 1,966 shares'),
    ('206111966',                       '206111966')
    AS c (raw, expected)
)
SELECT raw, expected, actual
FROM (
    SELECT raw, expected,
           {{ redact_birth_dates('raw', birth_date_pattern("'1966-06-11'::DATE")) }} AS actual
    FROM cases
)
WHERE actual IS DISTINCT FROM expected
