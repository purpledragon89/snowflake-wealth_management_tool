-- The redacted notes, calls and passages hold none of their own client's identifying values
-- (Decision 6): the tax ID, phone number or an account number in the household, in any format
-- the generator writes, or the date of birth as 04/09/1961, 1961-04-09 or April 9, 1961.
-- Numbers are compared as digits: every run of digits and separators in the text is reduced to its
-- digits, and fails if it contains a value's digits.
--
-- It also fails if no original note or call holds any of these values, since then it would check
-- nothing: about one note in ten and three calls in ten carry one.
-- Returns the source, ID and kind of value only, never the text or the value.
{{ config(tags=['ai']) }}
WITH texts AS (
    SELECT 'NOTES' AS source, note_id AS id, client_id, body AS original,
           COALESCE(subject || '\n', '') || body_redacted AS redacted
    FROM {{ ref('notes') }}
    UNION ALL
    SELECT 'CALLS', call_id, client_id, transcript, transcript_redacted FROM {{ ref('calls') }}
    UNION ALL
    SELECT 'CLIENT_PASSAGES', passage_id, client_id, NULL, passage_text
    FROM {{ ref('client_passages') }}
    WHERE client_id IS NOT NULL
),

numbers AS (
    SELECT client_id, 'tax ID' AS kind, REGEXP_REPLACE(tax_id, '[^0-9]', '') AS digits
    FROM {{ ref('clients') }}
    UNION ALL
    SELECT client_id, 'phone number', RIGHT(REGEXP_REPLACE(phone, '[^0-9]', ''), 10)
    FROM {{ ref('clients') }}
    UNION ALL
    SELECT c.client_id, 'account number', REGEXP_REPLACE(a.account_number, '[^0-9]', '')
    FROM {{ ref('clients') }} AS c
    JOIN {{ ref('accounts') }} AS a ON a.household_id = c.household_id
),

birth_dates AS (
    SELECT client_id, f.value::VARCHAR AS spelled
    FROM {{ ref('clients') }},
    LATERAL FLATTEN(INPUT => ARRAY_CONSTRUCT(
        TO_CHAR(date_of_birth, 'MM/DD/YYYY'),
        TO_CHAR(date_of_birth, 'YYYY-MM-DD'),
        DECODE(MONTH(date_of_birth), 1, 'January', 2, 'February', 3, 'March', 4, 'April', 5, 'May',
               6, 'June', 7, 'July', 8, 'August', 9, 'September', 10, 'October', 11, 'November',
               12, 'December') || ' ' || DAY(date_of_birth) || ', ' || YEAR(date_of_birth)
    )) AS f
    WHERE date_of_birth IS NOT NULL
),

-- Each text's runs of digits and separators, as digits, for the redacted and the original text.
runs AS (
    SELECT t.source, t.id, t.client_id, 'redacted' AS version, REGEXP_REPLACE(r.value::VARCHAR, '[^0-9]', '') AS digits
    FROM texts AS t,
    LATERAL FLATTEN(INPUT => REGEXP_SUBSTR_ALL(t.redacted, '[0-9][0-9 ().+-]*[0-9]')) AS r
    UNION ALL
    SELECT t.source, t.id, t.client_id, 'original', REGEXP_REPLACE(r.value::VARCHAR, '[^0-9]', '')
    FROM texts AS t,
    LATERAL FLATTEN(INPUT => REGEXP_SUBSTR_ALL(t.original, '[0-9][0-9 ().+-]*[0-9]')) AS r
),

found AS (
    SELECT DISTINCT r.source, r.id, r.version, n.kind
    FROM runs AS r
    JOIN numbers AS n
      ON n.client_id = r.client_id
     AND LENGTH(n.digits) >= 9
     AND CONTAINS(r.digits, n.digits)
    UNION
    SELECT DISTINCT t.source, t.id, v.version, 'date of birth'
    FROM texts AS t
    JOIN birth_dates AS b ON b.client_id = t.client_id
    JOIN (SELECT 'redacted' AS version UNION ALL SELECT 'original') AS v
      ON CONTAINS(IFF(v.version = 'redacted', t.redacted, t.original), b.spelled)
)

SELECT source, id, kind, 'still in the redacted text' AS problem
FROM found
WHERE version = 'redacted'

UNION ALL

SELECT 'NOTES and CALLS', NULL, NULL, 'no original text holds a planted value, so this test checks nothing'
FROM (SELECT COUNT(*) AS n FROM found WHERE version = 'original')
WHERE n = 0
