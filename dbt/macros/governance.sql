{#
  Governance on every build (README, Silver: Governance; design plan, Part B: Governance hooks).
  Set as a post-hook on every model in dbt_project.yml.

  apply_governance():
  - Tags each column its YAML marks config.meta.pii with GOVERNANCE.TAGS.PII = that value, on
    tables and views alike, so tag-based masking covers it. Rebuilt tables lose their tags, so this
    runs every time; setting a tag a column already has is harmless.
  - On a SILVER table (not a view), attaches a row access policy: AML_ONLY on flag_id for the AML
    tables, otherwise HOUSEHOLD_ROWS on household_id where the table has one. It reads
    POLICY_REFERENCES first, because an incremental table keeps its policy and attaching it twice
    fails, and it stops the build if the table carries a different row policy.
  - GOLD tables get HOUSEHOLD_ROWS from the tag on the GOLD schema, and a table can carry only one
    row access policy, so nothing is attached there. Views get tags only.

  The statements run through run_query, and the hook itself is a no-op SELECT.
#}
{% macro apply_governance() -%}
{%- if execute and model.resource_type == 'model' -%}
  {%- set kind = 'VIEW' if model.config.materialized == 'view' else 'TABLE' -%}
  {%- for column in model.columns.values() -%}
    {%- set pii = pii_value(column) -%}
    {%- if pii -%}
      {%- do run_query("ALTER " ~ kind ~ " " ~ this ~ " MODIFY COLUMN " ~ adapter.quote(column.name | upper)
                       ~ " SET TAG GOVERNANCE.TAGS.PII = '" ~ pii ~ "'") -%}
    {%- endif -%}
  {%- endfor -%}
  {%- if kind == 'TABLE' and this.schema | upper == 'SILVER' -%}
    {%- set policy = row_policy_for(this) -%}
    {%- if policy -%}
      {%- do attach_row_policy(this, policy[0], policy[1]) -%}
    {%- endif -%}
  {%- endif -%}
{%- endif -%}
SELECT 'governance applied' AS status
{%- endmacro %}

{# The row access policy and column a silver table should carry, as (policy, column), or none. #}
{% macro row_policy_for(relation) -%}
{%- set names = adapter.get_columns_in_relation(relation) | map(attribute='name') | map('upper') | list -%}
{%- if relation.identifier | upper in ('AML_FLAGS', 'AML_FLAG_TRANSACTIONS') -%}
  {{- return(('AML_ONLY', 'flag_id')) -}}
{%- elif 'HOUSEHOLD_ID' in names -%}
  {{- return(('HOUSEHOLD_ROWS', 'household_id')) -}}
{%- endif -%}
{{- return(none) -}}
{%- endmacro %}

{% macro attach_row_policy(relation, policy, column) -%}
{%- set attached = run_query(
      "SELECT policy_name FROM TABLE(" ~ relation.database ~ ".INFORMATION_SCHEMA.POLICY_REFERENCES("
      ~ "REF_ENTITY_NAME => '" ~ relation ~ "', REF_ENTITY_DOMAIN => 'table')) "
      ~ "WHERE policy_kind = 'ROW_ACCESS_POLICY'").columns[0].values() -%}
{%- if attached | length == 0 -%}
  {%- do run_query("ALTER TABLE " ~ relation ~ " ADD ROW ACCESS POLICY GOVERNANCE.POLICIES." ~ policy ~ " ON (" ~ column ~ ")") -%}
{%- elif attached[0] | upper != policy -%}
  {{ exceptions.raise_compiler_error(relation ~ " carries row access policy " ~ attached[0] ~ ", not " ~ policy) }}
{%- endif -%}
{%- endmacro %}

{#
  Every model that governance touches: a column marked pii, or a silver table that carries a row
  access policy. The governance test refs each one, so it runs after them, and fails at compile
  time if the graph has one that isn't listed here.
#}
{% macro governed_models() -%}
{{- return([
    'stg_crm__clients', 'stg_crm__notes', 'stg_phone__calls',
    'stg_custodian__accounts', 'stg_custodian__positions', 'stg_custodian__transactions',
    'stg_compliance__flags',
    'households', 'clients', 'accounts', 'positions_daily', 'transactions',
    'clients_history', 'households_history',
    'ips_extractions', 'ips_terms', 'ips_passages', 'notes', 'calls', 'client_passages',
    'aml_flags', 'aml_flag_transactions',
    'gold_clients_base', 'gold_accounts_base', 'gold_holdings_daily_base', 'gold_transactions_base'
]) -}}
{%- endmacro %}
