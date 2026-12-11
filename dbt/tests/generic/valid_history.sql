{#
  A history table's versions of each record line up (design plan, Part B: CRM history): no two
  versions share a valid_from, each version ends where the next begins, valid_from is before
  valid_to, and exactly one version per record is current, with no end. Returns each break.
#}
{% test valid_history(model, key) %}
WITH ordered AS (
    SELECT
        {{ key }} AS record_key,
        valid_from,
        valid_to,
        is_current,
        LEAD(valid_from) OVER (PARTITION BY {{ key }} ORDER BY valid_from) AS next_valid_from,
        COUNT(*) OVER (PARTITION BY {{ key }}, valid_from)                 AS same_start,
        COUNT_IF(is_current) OVER (PARTITION BY {{ key }})                 AS current_versions
    FROM {{ model }}
)

SELECT *
FROM ordered
WHERE same_start > 1
   OR current_versions <> 1
   OR valid_to IS DISTINCT FROM next_valid_from
   OR valid_from >= valid_to
   OR (is_current AND valid_to IS NOT NULL)
   OR (NOT is_current AND valid_to IS NULL)
{% endtest %}
