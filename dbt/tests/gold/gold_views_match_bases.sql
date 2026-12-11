-- Each gold view has its _BASE table's columns, in the same order, and wraps each column marked
-- pii in its governance function (README, Gold: How gold is protected). Compares the built
-- objects, so a YAML that forgot a column fails here. Returns each mismatch.
{% for name in gold_base_models() %}
-- depends_on: {{ ref(name) }}
-- depends_on: {{ ref(name[:-5]) }}
{% endfor %}
{%- set masked = [] -%}
{%- if execute -%}
  {%- for name in gold_base_models() -%}
    {%- set node = graph.nodes.values() | selectattr('resource_type', 'equalto', 'model') | selectattr('name', 'equalto', name) | first -%}
    {%- set view = graph.nodes.values() | selectattr('resource_type', 'equalto', 'model') | selectattr('name', 'equalto', name[:-5]) | first -%}
    {%- for column in node.columns.values() -%}
      {%- set pii = pii_value(column) -%}
      {%- if pii -%}
        {%- do masked.append((view.alias | upper, column.name | upper, pii)) -%}
      {%- endif -%}
    {%- endfor -%}
  {%- endfor -%}
{%- endif %}
WITH pairs AS (
    SELECT
        {% for name in gold_base_models() -%}
        {%- if not loop.first %} UNION ALL SELECT {% endif -%}
        '{{ ref(name[:-5]).identifier | upper }}' AS view_name, '{{ ref(name).identifier | upper }}' AS table_name
        {% endfor %}
),

columns AS (
    SELECT table_name, column_name, ordinal_position
    FROM {{ target.database }}.INFORMATION_SCHEMA.COLUMNS
    WHERE table_schema = 'GOLD'
),

base_columns AS (
    SELECT p.view_name, c.column_name, c.ordinal_position
    FROM pairs AS p JOIN columns AS c ON c.table_name = p.table_name
),

view_columns AS (
    SELECT p.view_name, c.column_name, c.ordinal_position
    FROM pairs AS p JOIN columns AS c ON c.table_name = p.view_name
),

column_mismatches AS (
    SELECT COALESCE(b.view_name, v.view_name) AS view_name,
           COALESCE(b.column_name, v.column_name) AS column_name,
           IFF(v.column_name IS NULL, 'base column missing or out of order in the view',
               'view column not in the base') AS problem
    FROM base_columns AS b
    FULL OUTER JOIN view_columns AS v
      ON v.view_name = b.view_name AND v.column_name = b.column_name AND v.ordinal_position = b.ordinal_position
    WHERE v.column_name IS NULL OR b.column_name IS NULL
),

masked (view_name, column_name, pii) AS (
    SELECT NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR WHERE FALSE
    {%- for view_name, column_name, pii in masked %}
    UNION ALL SELECT '{{ view_name }}', '{{ column_name }}', '{{ pii }}'
    {%- endfor %}
),

unmasked AS (
    SELECT m.view_name, m.column_name, 'not wrapped in MASK_' || m.pii AS problem
    FROM masked AS m
    LEFT JOIN {{ target.database }}.INFORMATION_SCHEMA.VIEWS AS v
      ON v.table_schema = 'GOLD' AND v.table_name = m.view_name
    WHERE v.view_definition IS NULL
       OR NOT CONTAINS(UPPER(v.view_definition),
                       'GOVERNANCE.POLICIES.MASK_' || m.pii || '(' || m.column_name || ', HOUSEHOLD_ID)')
)

SELECT * FROM column_mismatches
UNION ALL
SELECT * FROM unmasked
