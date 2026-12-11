{#
  For a column a source may leave out: whenever the source sent a value, the cleaned column has
  one. A NULL there means no cleaning rule read what was sent (README, Silver: How silver proves
  the data is clean). Joins each staging row back to its bronze row by file and row number,
  and returns only those keys, never the value sent.
#}
{% test cleaned_when_sent(model, column_name, bronze_table, sent) %}
SELECT m._file_name, m._file_row_number
FROM {{ model }} AS m
JOIN {{ source('bronze', bronze_table) }} AS b
  ON b._file_name = m._file_name AND b._file_row_number = m._file_row_number
WHERE m.{{ column_name }} IS NULL
  AND NULLIF(TRIM(({{ sent }})::VARCHAR), '') IS NOT NULL
{% endtest %}
