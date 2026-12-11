{#
  Dates and timestamps (spec, Planted data-quality problems). Each macro reads every reasonable
  way of writing its value, not only the formats the sources plant, and gives NULL only for
  text it can't read, which a test turns into a failed build. Every timestamp silver keeps is
  US Mountain Time, America/Denver, as TIMESTAMP_TZ with its offset, so the hour that repeats
  when daylight saving ends is never ambiguous.
#}

{# Year, month and day as text, as a DATE, or NULL if they aren't a real date. #}
{% macro _date_from_parts(year, month, day) -%}
  TRY_TO_DATE({{ year }} || '-' || LPAD({{ month }}, 2, '0') || '-' || LPAD({{ day }}, 2, '0'), 'YYYY-MM-DD')
{%- endmacro %}

{#
  A date written year first (2026-09-08, 2026/9/8, or with a time after it), month first
  (09/08/2026, 9-8-2026: the CRM always writes the month first), or with the month's name
  (Sep 8, 2026; September 8 2026; 8 Sep 2026).
#}
{% macro clean_date(column) -%}
  {%- set t = "TRIM(" ~ column ~ ")" -%}
  {%- set ymd = "'^(\\\\d{4})[-/.](\\\\d{1,2})[-/.](\\\\d{1,2})([T ].*)?$'" -%}
  {%- set mdy = "'^(\\\\d{1,2})[-/.](\\\\d{1,2})[-/.](\\\\d{4})$'" -%}
  {%- set mon_d_y = "'^([A-Za-z]{3,9})\\\\.? +(\\\\d{1,2})(st|nd|rd|th)?,? +(\\\\d{4})$'" -%}
  {%- set d_mon_y = "'^(\\\\d{1,2}) +([A-Za-z]{3,9})\\\\.?,? +(\\\\d{4})$'" -%}
  COALESCE(
    {{ _date_from_parts("REGEXP_SUBSTR(" ~ t ~ ", " ~ ymd ~ ", 1, 1, 'e', 1)",
                        "REGEXP_SUBSTR(" ~ t ~ ", " ~ ymd ~ ", 1, 1, 'e', 2)",
                        "REGEXP_SUBSTR(" ~ t ~ ", " ~ ymd ~ ", 1, 1, 'e', 3)") }},
    {{ _date_from_parts("REGEXP_SUBSTR(" ~ t ~ ", " ~ mdy ~ ", 1, 1, 'e', 3)",
                        "REGEXP_SUBSTR(" ~ t ~ ", " ~ mdy ~ ", 1, 1, 'e', 1)",
                        "REGEXP_SUBSTR(" ~ t ~ ", " ~ mdy ~ ", 1, 1, 'e', 2)") }},
    TRY_TO_DATE(
      LPAD(REGEXP_SUBSTR({{ t }}, {{ mon_d_y }}, 1, 1, 'e', 2), 2, '0') || ' '
      || INITCAP(LEFT(REGEXP_SUBSTR({{ t }}, {{ mon_d_y }}, 1, 1, 'e', 1), 3)) || ' '
      || REGEXP_SUBSTR({{ t }}, {{ mon_d_y }}, 1, 1, 'e', 4), 'DD MON YYYY'),
    TRY_TO_DATE(
      LPAD(REGEXP_SUBSTR({{ t }}, {{ d_mon_y }}, 1, 1, 'e', 1), 2, '0') || ' '
      || INITCAP(LEFT(REGEXP_SUBSTR({{ t }}, {{ d_mon_y }}, 1, 1, 'e', 2), 3)) || ' '
      || REGEXP_SUBSTR({{ t }}, {{ d_mon_y }}, 1, 1, 'e', 3), 'DD MON YYYY')
  )
{%- endmacro %}

{# A time of day: 10:03:11, 9:30, 10:03:11.250, 2:15 PM. #}
{% macro clean_time(column) -%}
  {%- set t = "UPPER(TRIM(" ~ column ~ "))" -%}
  COALESCE(
    TRY_TO_TIME({{ t }}, 'HH24:MI:SS.FF'),
    TRY_TO_TIME({{ t }}, 'HH24:MI:SS'),
    TRY_TO_TIME({{ t }}, 'HH24:MI'),
    TRY_TO_TIME(REGEXP_REPLACE({{ t }}, ' *([AP])\\.?M\\.?$', ' \\1M'), 'HH12:MI:SS AM'),
    TRY_TO_TIME(REGEXP_REPLACE({{ t }}, ' *([AP])\\.?M\\.?$', ' \\1M'), 'HH12:MI AM')
  )
{%- endmacro %}

{#
  A timestamp the sources write in UTC, 2026-03-09T06:00:00Z, in Mountain Time. Also reads a
  space for the T, fractional seconds, and an explicit offset such as +00:00 or -0500. One with
  no offset is read as UTC, because every source writes UTC.
#}
{% macro utc_to_mountain(column) -%}
  {%- set t = "REGEXP_REPLACE(REGEXP_REPLACE(REGEXP_REPLACE(UPPER(TRIM(" ~ column ~ ")), "
              ~ "'^(\\\\d{4}-\\\\d{2}-\\\\d{2}) +', '\\\\1T'), ' *Z$', '+00:00'), ' +([+-]\\\\d{2}:?\\\\d{2})$', '\\\\1')" -%}
  {%- set with_offset = "IFF(REGEXP_LIKE(" ~ t ~ ", '.*[+-]\\\\d{2}:?\\\\d{2}'), " ~ t ~ ", " ~ t ~ " || '+00:00')" -%}
  CONVERT_TIMEZONE('America/Denver', COALESCE(
    TRY_TO_TIMESTAMP_TZ({{ with_offset }}, 'YYYY-MM-DD"T"HH24:MI:SS.FFTZH:TZM'),
    TRY_TO_TIMESTAMP_TZ({{ with_offset }}, 'YYYY-MM-DD"T"HH24:MI:SSTZH:TZM'),
    TRY_TO_TIMESTAMP_TZ({{ with_offset }}, 'YYYY-MM-DD"T"HH24:MI:SS.FFTZHTZM'),
    TRY_TO_TIMESTAMP_TZ({{ with_offset }}, 'YYYY-MM-DD"T"HH24:MI:SSTZHTZM'),
    TRY_TO_TIMESTAMP_TZ({{ with_offset }}, 'YYYY-MM-DD"T"HH24:MITZH:TZM')))
{%- endmacro %}

{#
  The custodian's trade date and US Eastern time, in two columns, as one Mountain Time
  timestamp. The offset comes from the instant, not a fixed two hours: New York and Denver
  change their clocks an hour apart on the same night. TIMESTAMP_TZ_FROM_PARTS takes the zone
  by name, so the result never depends on the session's time zone.
#}
{% macro eastern_to_mountain(date_column, time_column) -%}
  {%- set d = clean_date(date_column) -%}
  {%- set t = clean_time(time_column) -%}
  CONVERT_TIMEZONE('America/Denver',
    TIMESTAMP_TZ_FROM_PARTS(YEAR({{ d }}), MONTH({{ d }}), DAY({{ d }}),
                            HOUR({{ t }}), MINUTE({{ t }}), SECOND({{ t }}), 0, 'America/New_York'))
{%- endmacro %}
