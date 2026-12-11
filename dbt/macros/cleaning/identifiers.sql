{#
  Tickers, IDs, account numbers, phone numbers and labels (spec, Planted data-quality problems).
  Each macro rebuilds the standard form from every reasonable variant, and gives NULL only for
  a value it can't read, which a test turns into a failed build.
#}

{#
  ' aapl', $AAPL, BRK.B, brk/b, BRK B and BRK_B become AAPL and BRK-B: trimmed, upper case, a
  hyphen before a share class. Old tickers such as FB pass through; the silver table maps them
  to current ones through the ticker_aliases seed, on the trade date.
#}
{% macro clean_ticker(column) -%}
  {%- set t = "REGEXP_REPLACE(REGEXP_REPLACE(UPPER(TRIM(" ~ column ~ ")), '^\\\\$', ''), '[./ _-]+', '-')" -%}
  IFF(REGEXP_LIKE({{ t }}, '[A-Z0-9]{1,6}(-[A-Z]{1,2})?'), {{ t }}, NULL)
{%- endmacro %}

{# HH45, hh-00045, HH 045 and HH_000045 become HH-00045. #}
{% macro clean_household_id(column) -%}
  {%- set number = "TRY_TO_NUMBER(REGEXP_SUBSTR(UPPER(TRIM(" ~ column ~ ")), '^HH[^0-9]*(\\\\d+)$', 1, 1, 'e', 1))" -%}
  IFF({{ number }} BETWEEN 1 AND 99999, 'HH-' || LPAD({{ number }}::VARCHAR, 5, '0'), NULL)
{%- endmacro %}

{# TR20260908000127, tr-20260908-000127 and TR 20260908 000127 become TR-20260908-000127. #}
{% macro clean_transaction_id(column) -%}
  {%- set t = "REGEXP_REPLACE(UPPER(" ~ column ~ "), '[^A-Z0-9]', '')" -%}
  IFF(REGEXP_LIKE({{ t }}, 'TR\\d{14}'),
      'TR-' || SUBSTR({{ t }}, 3, 8) || '-' || SUBSTR({{ t }}, 11, 6),
      NULL)
{%- endmacro %}

{#
  The custodian's activity file sends the account number in two parts: 8812 and 4471-09, or
  4471 09, or 447109, become 8812-4471-09. An office code that lost its leading zero is padded.
#}
{% macro account_number(office_column, account_column) -%}
  {%- set office = "REGEXP_REPLACE(" ~ office_column ~ ", '[^0-9]', '')" -%}
  {%- set account = "REGEXP_REPLACE(" ~ account_column ~ ", '[^0-9]', '')" -%}
  IFF(LENGTH({{ office }}) BETWEEN 1 AND 4 AND LENGTH({{ account }}) = 6,
      LPAD({{ office }}, 4, '0') || '-' || LEFT({{ account }}, 4) || '-' || RIGHT({{ account }}, 2),
      NULL)
{%- endmacro %}

{#
  The CRM sends the area code and the number apart: 212 and 555-0142 become +12125550142. Any
  punctuation is dropped, and a number field that already holds all ten digits, or eleven with
  the country code, is used as it is.
#}
{% macro clean_phone(area_column, number_column) -%}
  {%- set area = "REGEXP_REPLACE(" ~ area_column ~ ", '[^0-9]', '')" -%}
  {%- set number = "REGEXP_REPLACE(" ~ number_column ~ ", '[^0-9]', '')" -%}
  CASE
    WHEN LENGTH({{ number }}) = 7 AND LENGTH({{ area }}) = 3 THEN '+1' || {{ area }} || {{ number }}
    WHEN LENGTH({{ number }}) = 10 THEN '+1' || {{ number }}
    WHEN LENGTH({{ number }}) = 11 AND LEFT({{ number }}, 1) = '1' THEN '+' || {{ number }}
  END
{%- endmacro %}

{#
  Label variants such as Moderate Growth, moderate-growth, MODERATE_GROWTH and MOD_GROWTH become
  one code. Labels are compared with case, spaces and punctuation ignored, so the label_maps
  seed needs only the variants that differ in their letters, such as MOD_GROWTH. The seed is
  read when the model compiles and inlined as a CASE, so a staging view still doesn't join.
  A label the seed can't match gives NULL.
#}
{% macro _label_key(expression) -%}
  REGEXP_REPLACE(UPPER({{ expression }}), '[^A-Z0-9]', '')
{%- endmacro %}

{% macro clean_label(field, column) -%}
  {%- set maps = ref('label_maps') -%}
  {%- set codes = {} -%}
  {%- if execute -%}
    {%- set rows = run_query(
          "SELECT DISTINCT " ~ _label_key('label') ~ " AS key, code FROM " ~ maps
          ~ " WHERE field = '" ~ field ~ "' ORDER BY key").rows -%}
    {%- for row in rows -%}
      {%- if row[0] in codes and codes[row[0]] != row[1] -%}
        {{ exceptions.raise_compiler_error("label_maps maps " ~ row[0] ~ " to both " ~ codes[row[0]] ~ " and " ~ row[1]) }}
      {%- endif -%}
      {%- do codes.update({row[0]: row[1]}) -%}
    {%- endfor -%}
  {%- endif -%}
  CASE {{ _label_key(column) }}
  {%- for key, code in codes.items() %}
    WHEN '{{ key }}' THEN '{{ code }}'
  {%- endfor %}
  END
{%- endmacro %}
