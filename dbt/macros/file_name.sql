{#
  Every staging view reads its file's business date and version from the file name, which
  follows <source>/<entity>/<date>/<entity>_<date>_v<n>.<ext>.gz (spec, Conventions: Files).
  A name that doesn't fit gives NULL, which the not_null tests catch.
#}
{% macro file_business_date(column) -%}
  TRY_TO_DATE(REGEXP_SUBSTR({{ column }}, '/(\\d{4}-\\d{2}-\\d{2})/', 1, 1, 'e', 1))
{%- endmacro %}

{% macro file_version(column) -%}
  TRY_TO_NUMBER(REGEXP_SUBSTR({{ column }}, '_v(\\d+)\\.[a-z]+\\.gz$', 1, 1, 'e', 1))
{%- endmacro %}

{#
  Yahoo's numbers carry float noise, such as 231.17999267578125. Rounding to four decimals
  removes it (design plan, Decision 7). Text that isn't a number gives NULL.
#}
{% macro yahoo_number(column, scale=4) -%}
  ROUND(TRY_TO_DOUBLE({{ column }}), {{ scale }})::NUMBER(18, {{ scale }})
{%- endmacro %}
