{# No two rows share the same values in these columns. dbt has no built-in test for a compound key. #}
{% test unique_combination(model, columns) %}
SELECT {{ columns | join(', ') }}, COUNT(*) AS copies
FROM {{ model }}
GROUP BY {{ columns | join(', ') }}
HAVING COUNT(*) > 1
{% endtest %}
