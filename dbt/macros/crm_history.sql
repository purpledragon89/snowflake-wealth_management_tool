{#
  A CRM entity's full history, one row per version (design plan, Decision 2; README, Silver:
  Versions, keys and history). Bronze keeps every CRM file, and each file after the first holds
  only the records that changed that day, so every version is already there.

  - A version is one record at one updated_at. If the same version arrives more than once, the
    latest file wins, as in the current tables.
  - valid_from is the version's updated_at, and valid_to the next version's (exclusive), or null
    for the current version. Two changes on one day are two versions.
  - A delete repeats the full record, so it's the record's last version, with is_active false.
    It closes the version before it, and it's the current version, as CLIENTS keeps it.
  - Rebuilt from bronze on each run, like the rest of silver.

  columns: the staging columns to keep, besides the key.
#}
{% macro crm_history(staging_model, crm_entity, key, columns) -%}
WITH versions AS (
    SELECT *
    FROM {{ ref(staging_model) }}
    WHERE {{ only_loaded('crm', crm_entity) }}
    QUALIFY ROW_NUMBER() OVER (
        PARTITION BY {{ key }}, updated_at
        ORDER BY _business_date DESC, _file_version DESC, _file_row_number DESC
    ) = 1
)

SELECT
    {{ key }},
    {%- for column in columns %}
    {{ column }},
    {%- endfor %}
    op <> 'delete'                                                                  AS is_active,
    ROW_NUMBER() OVER (PARTITION BY {{ key }} ORDER BY updated_at)                  AS version_number,
    updated_at                                                                      AS valid_from,
    LEAD(updated_at) OVER (PARTITION BY {{ key }} ORDER BY updated_at)              AS valid_to,
    LEAD(updated_at) OVER (PARTITION BY {{ key }} ORDER BY updated_at) IS NULL      AS is_current,
    _business_date                                                                  AS changed_on,
    _file_name
FROM versions
{%- endmacro %}
