{#
  Only files the load audit marks LOADED reach silver (design plan, Part B). A file cut short is
  audited REJECTED or TRUNCATED, so its rows stay in bronze and never reach a silver table.

  Use in a WHERE clause on a staging view, which carries _file_name:
    WHERE {{ only_loaded('custodian', 'positions') }}
#}
{% macro only_loaded(source_name, entity) -%}
_file_name IN (
    SELECT file_name
    FROM {{ source('bronze', 'load_audit') }}
    WHERE source = '{{ source_name }}' AND entity = '{{ entity }}' AND status = 'LOADED'
)
{%- endmacro %}
