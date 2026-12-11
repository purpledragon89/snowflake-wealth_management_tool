-- Each suspicious-activity flag's latest record (spec, 11; README, Silver). The compliance extract
-- arrives every business day, usually empty. The latest file wins, so a status change replaces the
-- flag's earlier record. Carries AML_ONLY on flag_id (the governance post-hook), so only the AML
-- officer and the transform service see a row, and never through an agent.
SELECT
    flag_id,
    account_number,
    household_id,
    pattern,
    detected_on,
    window_start,
    window_end,
    total_amount,
    status,
    _business_date      AS changed_on,
    _file_name
FROM {{ ref('stg_compliance__flags') }}
WHERE {{ only_loaded('compliance', 'flags') }}
QUALIFY ROW_NUMBER() OVER (
    PARTITION BY flag_id
    ORDER BY _business_date DESC, _file_version DESC, _file_row_number DESC
) = 1
