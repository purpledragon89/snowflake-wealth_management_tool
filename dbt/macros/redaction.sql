{#
  Redaction for client text (README, Silver: AI enrichment; design plan, Part B).

  redact_text(expression): AI_REDACT, then redact_patterns. AI_REDACT finds names, phone numbers,
  dates of birth, tax IDs and the like, and writes placeholders such as [NAME]. Its input and
  output together must stay under about 4,096 tokens, with at most 1,024 out, so callers pass at
  most about 3,000 characters; CALLS splits long transcripts first.

  redact_patterns(expression): a deterministic pass for the formats the firm's text carries and
  AI_REDACT might miss, applied after it. AI_REDACT has no account-number category, so this is
  what removes account numbers. In order:
    - account numbers, 8812-4471-09, 8812 4471 09 or 8812447109: [ACCOUNT_NUMBER]
    - US phone numbers, (212) 555-0142, 212-555-0142, 212.555.0142 or +12125550142: [PHONE_NUMBER]
    - tax IDs, 900-12-3456, 900 12 3456 or 900123456: [NATIONAL_ID], the label AI_REDACT gives them
  Each pattern must stand alone, with no digit just before or after it, so a longer number such as
  a dollar amount without separators isn't cut into pieces. A match uses up the character after
  it, so of two numbers one space apart the first pass replaces only the first: each pattern runs
  twice, and the second pass finds what the first skipped.
#}

{% macro redact_patterns(expression) -%}
{#- Block sets keep the text as written: '\\1' in SQL is the backreference \1. -#}
{%- set account -%}'(^|[^0-9])[0-9]{4}[ -]?[0-9]{4}[ -]?[0-9]{2}([^0-9]|$)', '\\1[ACCOUNT_NUMBER]\\2'{%- endset -%}
{%- set phone -%}'(^|[^0-9])(\\+?1[ .-]?)?\\(?[0-9]{3}\\)?[ .-]?[0-9]{3}[ .-]?[0-9]{4}([^0-9]|$)', '\\1[PHONE_NUMBER]\\3'{%- endset -%}
{%- set tax_id -%}'(^|[^0-9])[0-9]{3}[ -]?[0-9]{2}[ -]?[0-9]{4}([^0-9]|$)', '\\1[NATIONAL_ID]\\2'{%- endset -%}
{%- set ns = namespace(sql=expression) -%}
{%- for arguments in [account, account, phone, phone, tax_id, tax_id] -%}
{%- set ns.sql = 'REGEXP_REPLACE(' ~ ns.sql ~ ', ' ~ arguments ~ ')' -%}
{%- endfor -%}
{{ ns.sql }}
{%- endmacro %}

{% macro redact_text(expression) -%}
{{ redact_patterns('AI_REDACT(' ~ expression ~ ')') }}
{%- endmacro %}

{# True when a text still holds something shaped like a tax ID, for the tests. #}
{% macro has_tax_id_pattern(expression) -%}
REGEXP_LIKE({{ expression }}, '(.*[^0-9])?[0-9]{3}[ -]?[0-9]{2}[ -]?[0-9]{4}([^0-9].*)?', 's')
{%- endmacro %}

{#
  CLIENT_PASSAGES' post-hook: drops the passages of a statement a newer one has replaced, so the
  search returns only each household's current statement. Runs after the incremental append.

  A statement is replaced when the household has one with a later effective date, or the same date
  and a later version. That's found with a self-join, not a window: Snowflake rejects an IN
  subquery with a window function over a table with a row access policy ("Unsupported subquery
  type"), and IPS_PASSAGES has HOUSEHOLD_ROWS. Checked on the account, 2026-12-10.
#}
{% macro drop_superseded_statement_passages() -%}
DELETE FROM {{ this }}
WHERE document_type = 'investment policy statement'
  AND document_id IN (
      SELECT older.file_name
      FROM {{ ref('ips_passages') }} AS older
      JOIN {{ ref('ips_passages') }} AS newer
        ON newer.household_id = older.household_id
       AND (newer.effective_date > older.effective_date
            OR (newer.effective_date = older.effective_date AND newer.file_version > older.file_version))
  )
{%- endmacro %}

{#
  Dates of birth (2026-12-10). AI_REDACT finds most, but missed one in the full run, written with
  no "date of birth" near it. A row's household is known, so its clients' dates of birth can be
  matched exactly, in every common form, rather than guessed at.

  birth_date_pattern(date): a regular expression matching one date in the forms people write it,
  any capitalization, two- or four-digit year. For 1966-06-11:
    - month first:   6/11/1966, 06-11-66, 06.11.1966, 6 11 1966
    - day first:     11/06/1966, 11.6.66
    - year first:    1966-06-11, 1966/6/11
    - no separators: 06111966, 19660611
    - month name:    June 11, 1966; Jun 11 1966; Jun. 11th, '66; Sept. 5, 1960
    - day, then name: 11 June 1966; 11th June, 1966; 11th of June, 1966
  It has no groups of its own, so redact_birth_dates can refer to its boundary groups by number.
  Its looseness (a day suffix is any two letters, a century is optional digits) can only match
  that one date, so it can't reach another.

  redact_birth_dates(text, pattern): replaces each match, standing alone, with [DATE_OF_BIRTH].

  redact_known_birth_dates(column): a post-hook UPDATE on NOTES and CALLS, with the pattern of
  every date of birth in the row's household. An UPDATE after the build, not part of the AI step,
  so it reaches rows already stored without another AI call, and a rerun changes nothing.
#}
{% macro birth_date_pattern(dob) -%}
{%- set yyyy = "YEAR(" ~ dob ~ ")::VARCHAR" -%}
{%- set m = "'0?' || MONTH(" ~ dob ~ ")" -%}
{%- set d = "'0?' || DAY(" ~ dob ~ ")" -%}
{%- set mm = "LPAD(MONTH(" ~ dob ~ ")::VARCHAR, 2, '0')" -%}
{%- set dd = "LPAD(DAY(" ~ dob ~ ")::VARCHAR, 2, '0')" -%}
{%- set y = "LEFT(" ~ yyyy ~ ", 1) || '?' || SUBSTR(" ~ yyyy ~ ", 2, 1) || '?' || RIGHT(" ~ yyyy ~ ", 2)" -%}
{%- set mon = "LOWER(LEFT(MONTHNAME(" ~ dob ~ "), 3)) || '[a-z]*\\.?'" -%}
{%- set sep = "'[-/. ]'" -%}
(
       {{ m }} || {{ sep }} || {{ d }} || {{ sep }} || {{ y }}
    || '|' || {{ d }} || {{ sep }} || {{ m }} || {{ sep }} || {{ y }}
    || '|' || {{ yyyy }} || {{ sep }} || {{ m }} || {{ sep }} || {{ d }}
    || '|' || {{ mm }} || {{ dd }} || {{ yyyy }}
    || '|' || {{ yyyy }} || {{ mm }} || {{ dd }}
    || '|' || {{ mon }} || ' ?' || {{ d }} || '[a-z]{0,2},? ?''?' || {{ y }}
    || '|' || {{ d }} || '[a-z]{0,2} ' || {{ mon }} || ',? ?''?' || {{ y }}
    || '|' || {{ d }} || '[a-z]{0,2} of ' || {{ mon }} || ',? ?''?' || {{ y }}
)
{%- endmacro %}

{% macro redact_birth_dates(text, pattern) -%}
REGEXP_REPLACE({{ text }}, '(^|[^0-9a-z])(' || {{ pattern }} || ')([^0-9]|$)', '\\1[DATE_OF_BIRTH]\\3', 1, 0, 'i')
{%- endmacro %}

{% macro redact_known_birth_dates(column) -%}
UPDATE {{ this }} AS t
SET {{ column }} = {{ redact_birth_dates('t.' ~ column, 'd.pattern') }}
FROM (
    SELECT household_id, LISTAGG(DISTINCT {{ birth_date_pattern('date_of_birth') }}, '|') AS pattern
    FROM {{ ref('clients') }}
    WHERE date_of_birth IS NOT NULL
    GROUP BY household_id
) AS d
WHERE d.household_id = t.household_id
  AND REGEXP_LIKE(t.{{ column }}, '(.*[^0-9a-z])?(' || d.pattern || ')([^0-9].*)?', 'is')
{%- endmacro %}
