{#
  Money, signs and percentages (spec, Planted data-quality problems). Each macro reads every
  reasonable way of writing its value and gives NULL only for text it can't read, which a test
  turns into a failed build. The one deliberate NULL is an ambiguous percentage.
#}

{#
  Money as 34677.00, $34,677.00, -$1,234.50, $ 1 234.50, (1,234.50) or USD 1234.5: currency
  signs, codes, separators and spaces are dropped, and parentheses mean a negative amount.
  Rounded to the cent.
#}
{% macro clean_money(column) -%}
  {%- set t = "UPPER(TRIM(" ~ column ~ "))" -%}
  {%- set digits = "REGEXP_REPLACE(" ~ t ~ ", '[^0-9.-]', '')" -%}
  ROUND(
    IFF(REGEXP_LIKE({{ t }}, '\\(.*\\)'), -1, 1)
    * TRY_TO_DECIMAL(NULLIF({{ digits }}, ''), 38, 6),
    2)::NUMBER(18, 2)
{%- endmacro %}

{#
  A buy, withdrawal or fee takes money out of the account; everything else puts it in. A few
  arrive with the wrong sign. An unknown type gives NULL.
#}
{% macro signed_amount(type_column, amount_column) -%}
  CASE UPPER(TRIM({{ type_column }}))
    WHEN 'BUY' THEN -ABS({{ amount_column }})
    WHEN 'WITHDRAWAL' THEN -ABS({{ amount_column }})
    WHEN 'FEE' THEN -ABS({{ amount_column }})
    WHEN 'SELL' THEN ABS({{ amount_column }})
    WHEN 'DIVIDEND' THEN ABS({{ amount_column }})
    WHEN 'INTEREST' THEN ABS({{ amount_column }})
    WHEN 'DEPOSIT' THEN ABS({{ amount_column }})
  END
{%- endmacro %}

{#
  A percentage as a number from 0 to 100, from 50%, 50 percent, 50 pct, 0.50, fifty percent or
  Fifty-Five Percent. A fraction from 0 to 1 is read as a share of 1. A bare number above 1,
  such as 50, could mean 50% or 5,000%, so it gives NULL, as does anything above 100.
#}
{% macro clean_percent(column) -%}
  {%- set words = {
      'zero': 0, 'five': 5, 'ten': 10, 'fifteen': 15, 'twenty': 20, 'twenty five': 25, 'thirty': 30,
      'thirty five': 35, 'forty': 40, 'forty five': 45, 'fifty': 50, 'fifty five': 55, 'sixty': 60,
      'sixty five': 65, 'seventy': 70, 'seventy five': 75, 'eighty': 80, 'eighty five': 85,
      'ninety': 90, 'ninety five': 95, 'one hundred': 100, 'a hundred': 100, 'hundred': 100} -%}
  {%- set t = "REGEXP_REPLACE(LOWER(TRIM(" ~ column ~ ")), '[-_ ]+', ' ')" -%}
  {%- set suffix = "'.*(%|percent|per cent|pct)'" -%}
  {%- set stem = "TRIM(REGEXP_REPLACE(" ~ t ~ ", ' *(%|percent|per cent|pct)$', ''))" -%}
  {%- set number = "TRY_TO_DECIMAL(" ~ stem ~ ", 9, 4)" -%}
  {%- set fraction = "TRY_TO_DECIMAL(" ~ t ~ ", 9, 4)" -%}
  (CASE
    WHEN REGEXP_LIKE({{ t }}, {{ suffix }}) AND {{ number }} IS NOT NULL
      THEN IFF({{ number }} BETWEEN 0 AND 100, {{ number }}, NULL)
    {%- for word, value in words.items() %}
    WHEN REGEXP_LIKE({{ t }}, {{ suffix }}) AND {{ stem }} = '{{ word }}' THEN {{ value }}
    {%- endfor %}
    WHEN {{ fraction }} BETWEEN 0 AND 1 THEN {{ fraction }} * 100
  END)::NUMBER(6, 2)
{%- endmacro %}
