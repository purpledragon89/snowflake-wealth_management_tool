-- Governance is on the built objects (README, Silver: Governance; build plan, step 6):
--   * every column a model's YAML marks pii carries GOVERNANCE.TAGS.PII with that value;
--   * every silver table with household_id carries HOUSEHOLD_ROWS, and the AML tables AML_ONLY.
-- Reads TAG_REFERENCES_ALL_COLUMNS and POLICY_REFERENCES, which are current, unlike
-- ACCOUNT_USAGE. A model not built yet (such as an AI model before step 8) is skipped; its own
-- build reports it. Returns each missing tag or policy.
{% for name in governed_models() %}
-- depends_on: {{ ref(name) }}
{% endfor %}
{%- set tags = [] -%}
{%- set policies = [] -%}
{%- if execute -%}
  {%- for node in graph.nodes.values() if node.resource_type == 'model' -%}
    {%- set marked = [] -%}
    {%- for column in node.columns.values() -%}
      {%- set pii = pii_value(column) -%}
      {%- if pii -%}{%- do marked.append((column.name | upper, pii)) -%}{%- endif -%}
    {%- endfor -%}
    {%- if marked and node.name not in governed_models() -%}
      {{ exceptions.raise_compiler_error(node.name ~ " marks pii columns but isn't in governed_models() in macros/governance.sql") }}
    {%- endif -%}
    {%- if marked -%}
      {%- set relation = adapter.get_relation(node.database, node.schema, node.alias or node.name) -%}
      {%- if relation is not none -%}
        {%- for column_name, pii in marked -%}
          {%- do tags.append((relation | string | upper, column_name, pii)) -%}
        {%- endfor -%}
      {%- endif -%}
    {%- endif -%}
  {%- endfor -%}
  {%- set silver = run_query(
        "SELECT t.table_catalog || '.' || t.table_schema || '.' || t.table_name AS relation, "
        ~ "IFF(t.table_name IN ('AML_FLAGS', 'AML_FLAG_TRANSACTIONS'), 'AML_ONLY', 'HOUSEHOLD_ROWS') AS policy "
        ~ "FROM " ~ target.database ~ ".INFORMATION_SCHEMA.TABLES AS t "
        ~ "WHERE t.table_schema = 'SILVER' AND t.table_type = 'BASE TABLE' "
        ~ "AND (t.table_name IN ('AML_FLAGS', 'AML_FLAG_TRANSACTIONS') OR EXISTS ("
        ~ "SELECT 1 FROM " ~ target.database ~ ".INFORMATION_SCHEMA.COLUMNS AS c "
        ~ "WHERE c.table_schema = t.table_schema AND c.table_name = t.table_name AND c.column_name = 'HOUSEHOLD_ID')) "
        ~ "ORDER BY 1") -%}
  {%- for row in silver.rows -%}
    {%- do policies.append((row[0], row[1])) -%}
  {%- endfor -%}
{%- endif -%}
{%- set tagged_relations = tags | map(attribute=0) | unique | list %}

WITH expected_tags (relation, column_name, pii) AS (
    SELECT NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR WHERE FALSE
    {%- for relation, column_name, pii in tags %}
    UNION ALL SELECT '{{ relation }}', '{{ column_name }}', '{{ pii }}'
    {%- endfor %}
),

actual_tags (relation, column_name, pii) AS (
    SELECT NULL::VARCHAR, NULL::VARCHAR, NULL::VARCHAR WHERE FALSE
    {%- for relation in tagged_relations %}
    UNION ALL
    SELECT '{{ relation }}', column_name, tag_value
    FROM TABLE({{ target.database }}.INFORMATION_SCHEMA.TAG_REFERENCES_ALL_COLUMNS('{{ relation }}', 'table'))
    WHERE tag_database = 'GOVERNANCE' AND tag_schema = 'TAGS' AND tag_name = 'PII'
    {%- endfor %}
),

expected_policies (relation, policy) AS (
    SELECT NULL::VARCHAR, NULL::VARCHAR WHERE FALSE
    {%- for relation, policy in policies %}
    UNION ALL SELECT '{{ relation }}', '{{ policy }}'
    {%- endfor %}
),

actual_policies (relation, policy) AS (
    SELECT NULL::VARCHAR, NULL::VARCHAR WHERE FALSE
    {%- for relation, policy in policies %}
    UNION ALL
    SELECT '{{ relation }}', policy_name
    FROM TABLE({{ target.database }}.INFORMATION_SCHEMA.POLICY_REFERENCES(
        REF_ENTITY_NAME => '{{ relation }}', REF_ENTITY_DOMAIN => 'table'))
    WHERE policy_kind = 'ROW_ACCESS_POLICY'
    {%- endfor %}
)

SELECT e.relation, e.column_name AS item, 'missing PII tag ' || e.pii AS problem
FROM expected_tags AS e
LEFT JOIN actual_tags AS a
  ON a.relation = e.relation AND a.column_name = e.column_name AND a.pii = e.pii
WHERE a.relation IS NULL

UNION ALL

SELECT e.relation, e.policy, 'missing row access policy'
FROM expected_policies AS e
LEFT JOIN actual_policies AS a ON a.relation = e.relation AND a.policy = e.policy
WHERE a.relation IS NULL
