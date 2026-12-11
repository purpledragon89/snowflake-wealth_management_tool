-- redact_patterns removes every format of account number, phone number and tax ID the firm's text
-- carries (macros/redaction.sql), including two in a row, and leaves dates, times and dollar
-- amounts alone. No AI call: this runs on the transform warehouse.
WITH cases AS (
  SELECT * FROM VALUES
    ('acct 8812-4471-09.',                       'acct [ACCOUNT_NUMBER].'),
    ('acct 8812447109',                          'acct [ACCOUNT_NUMBER]'),
    ('8812 4471 09 and 8812-4471-10',            '[ACCOUNT_NUMBER] and [ACCOUNT_NUMBER]'),
    ('call (212) 555-0142',                      'call [PHONE_NUMBER]'),
    ('call 212-555-0142 or 212.555.0142',        'call [PHONE_NUMBER] or [PHONE_NUMBER]'),
    ('call +12125550142.',                       'call [PHONE_NUMBER].'),
    ('SSN 900-12-3456',                          'SSN [NATIONAL_ID]'),
    ('SSN 900 12 3456, 900123456',               'SSN [NATIONAL_ID], [NATIONAL_ID]'),
    ('900123456 900123457',                      '[NATIONAL_ID] [NATIONAL_ID]'),
    ('on 2026-03-02 at 10:30, $450,000',         'on 2026-03-02 at 10:30, $450,000'),
    ('born 04/09/1961',                          'born 04/09/1961'),
    ('a 12345678901234 reference',               'a 12345678901234 reference'),
    ('',                                         '')
    AS c (raw, expected)
)
SELECT raw, expected, actual
FROM (SELECT raw, expected, {{ redact_patterns('raw') }} AS actual FROM cases)
WHERE actual IS DISTINCT FROM expected
