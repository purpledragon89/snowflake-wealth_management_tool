-- clean_label maps every variant in the label_maps seed to its code, and others that differ
-- only in case, spaces or punctuation. A label the seed can't match gives NULL.
WITH cases AS (
  SELECT label AS raw, code AS expected FROM {{ ref('label_maps') }} WHERE field = 'risk_profile'
  UNION ALL
  SELECT * FROM VALUES
    (' Moderate Growth ', 'MODERATE_GROWTH'), ('moderate growth', 'MODERATE_GROWTH'),
    ('Moderate/Growth', 'MODERATE_GROWTH'), ('mod-growth', 'MODERATE_GROWTH'),
    ('Moderately Aggressive', NULL)
    AS c (raw, expected)
)
SELECT raw, expected, actual
FROM (SELECT raw, expected, {{ clean_label('risk_profile', 'raw') }} AS actual FROM cases)
WHERE actual IS DISTINCT FROM expected
