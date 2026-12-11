{#
  Schemas are exactly SILVER, GOLD, AML and AI, as step 1 created them, never <target>_SILVER.
  A model with no custom schema goes to the target's schema, SILVER.
#}
{% macro generate_schema_name(custom_schema_name, node) -%}
  {%- if custom_schema_name is none -%}
    {{ target.schema }}
  {%- else -%}
    {{ custom_schema_name | trim | upper }}
  {%- endif -%}
{%- endmacro %}
