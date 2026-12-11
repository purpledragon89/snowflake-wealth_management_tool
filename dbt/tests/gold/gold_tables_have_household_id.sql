-- Every gold table with client data has a household_id column (README, Gold). The tag-based row
-- access policy on the GOLD schema silently skips a table without one. Only tables marked
-- config.meta.public (securities and prices) may go without. Reads the built tables, not the YAML.
-- Returns each table that breaks the rule.
{% for name in gold_base_models() %}
-- depends_on: {{ ref(name) }}
{% endfor %}
{%- set checked = [] -%}
{%- if execute -%}
  {%- for node in graph.nodes.values() if node.resource_type == 'model' and node.schema | upper == 'GOLD' and node.config.materialized != 'view' -%}
    {%- if node.name not in gold_base_models() -%}
      {{ exceptions.raise_compiler_error(node.name ~ " is a gold table missing from gold_base_models() in macros/gold_view.sql") }}
    {%- endif -%}
    {%- if not node.config.meta.get('public') -%}
      {%- do checked.append(node.alias | upper) -%}
    {%- endif -%}
  {%- endfor -%}
{%- endif %}
SELECT t.table_name
FROM (
    SELECT NULL::VARCHAR AS table_name WHERE FALSE
    {%- for table_name in checked %}
    UNION ALL SELECT '{{ table_name }}'
    {%- endfor %}
) AS t
WHERE NOT EXISTS (
    SELECT 1
    FROM {{ target.database }}.INFORMATION_SCHEMA.COLUMNS AS c
    WHERE c.table_schema = 'GOLD' AND c.table_name = t.table_name AND c.column_name = 'HOUSEHOLD_ID'
)
