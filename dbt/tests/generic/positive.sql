{# Every value is above zero. A null fails too. #}
{% test positive(model, column_name) %}
SELECT {{ column_name }}
FROM {{ model }}
WHERE {{ column_name }} IS NULL OR {{ column_name }} <= 0
{% endtest %}
