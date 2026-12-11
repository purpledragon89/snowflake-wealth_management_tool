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

{#
  The columns every staging view carries from its bronze row: the business date and version
  from the file name, and where the row came from. Silver uses them to keep the latest version
  and to read only files the load audit marks LOADED.
#}
{% macro file_columns() -%}
    {{ file_business_date('_file_name') }} AS _business_date,
    {{ file_version('_file_name') }}       AS _file_version,
    _file_name,
    _file_row_number,
    _loaded_at
{%- endmacro %}

{# Empty text as NULL, so an optional field the source left blank reads as not sent. #}
{% macro sent(expression) -%}
  NULLIF(TRIM({{ expression }}), '')
{%- endmacro %}
