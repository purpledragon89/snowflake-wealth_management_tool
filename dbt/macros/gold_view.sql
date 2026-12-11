{#
  The secure view in front of a gold _BASE table (README, Gold; design plan, Decision 3). Each
  gold view model is one call:

    {{ config(alias='HOUSEHOLDS', materialized='view', secure=true) }}
    {{ gold_view('gold_households_base') }}

  It reads the base model's columns from its YAML, in order, and:
  - wraps each column marked config.meta.pii in the governance function of the same name,
    MASK_<pii>(column, household_id), so advisor-level values show only for the user's own clients;
  - keeps only rows whose household is in GOVERNANCE.ACCESS.MY_HOUSEHOLDS, when the base has a
    household_id. A base without one must be marked config.meta.public: true, or this fails.

  The YAML must list every column of the base table; a test compares the view's columns with the
  table's. At parse time the graph isn't available, so the macro only registers the ref.
#}
{% macro gold_view(base_model) -%}
{%- if not execute -%}
SELECT * FROM {{ ref(base_model) }}
{%- else -%}
{%- set node = graph.nodes.values() | selectattr('resource_type', 'equalto', 'model')
                                     | selectattr('name', 'equalto', base_model) | first -%}
{%- if node is none -%}
  {{ exceptions.raise_compiler_error("gold_view: no model named " ~ base_model) }}
{%- endif -%}
{%- set columns = node.columns.values() | list -%}
{%- if columns | length == 0 -%}
  {{ exceptions.raise_compiler_error("gold_view: " ~ base_model ~ " lists no columns in its YAML") }}
{%- endif -%}
{%- set names = columns | map(attribute='name') | map('lower') | list -%}
{%- set has_household = 'household_id' in names -%}
{%- if not has_household and not node.config.meta.get('public') -%}
  {{ exceptions.raise_compiler_error("gold_view: " ~ base_model ~ " has no household_id and isn't marked public") }}
{%- endif %}
SELECT
{%- for column in columns %}
  {%- set pii = pii_value(column) %}
  {%- if pii %}
    {%- if pii not in ('TAX_ID', 'DATE_OF_BIRTH', 'ACCOUNT_NUMBER', 'UNREDACTED_TEXT') -%}
      {{ exceptions.raise_compiler_error("gold_view: no view masking function for pii " ~ pii ~ " on " ~ base_model ~ "." ~ column.name) }}
    {%- endif -%}
    {%- if not has_household -%}
      {{ exceptions.raise_compiler_error("gold_view: " ~ base_model ~ "." ~ column.name ~ " is marked pii but the table has no household_id") }}
    {%- endif %}
    GOVERNANCE.POLICIES.MASK_{{ pii }}({{ column.name }}, household_id) AS {{ column.name }}{{ ',' if not loop.last }}
  {%- else %}
    {{ column.name }}{{ ',' if not loop.last }}
  {%- endif %}
{%- endfor %}
FROM {{ ref(base_model) }}
{%- if has_household %}
WHERE household_id IN (SELECT household_id FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS)
{%- endif %}
{%- endif -%}
{%- endmacro %}

{#
  A column's PII tag value from its YAML: config.meta.pii, or meta.pii as older YAML writes it.
  Upper case, or none. Works on the graph's column dicts and on a running model's column objects.
#}
{% macro pii_value(column) -%}
{%- set config_meta = (column.config.meta if column.config else none) or {} -%}
{%- set meta = column.meta or {} -%}
{%- set value = config_meta.get('pii') or meta.get('pii') -%}
{{- return(value | upper if value else none) -}}
{%- endmacro %}

{#
  Every gold _BASE model. The gold tests ref each one, so they run after gold builds, and fail at
  compile time if a gold table exists in the project that isn't listed here.
#}
{% macro gold_base_models() -%}
{{- return([
    'gold_households_base', 'gold_clients_base', 'gold_accounts_base', 'gold_holdings_daily_base',
    'gold_transactions_base', 'gold_performance_daily_base', 'gold_allocation_base', 'gold_fees_base',
    'gold_securities_base', 'gold_prices_daily_base'
]) -}}
{%- endmacro %}
