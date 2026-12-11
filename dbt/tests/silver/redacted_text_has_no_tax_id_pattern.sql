-- No redacted text the search reads, or that a role without UNREDACTED_TEXT sees, still holds
-- anything shaped like a tax ID (README, Silver: AI enrichment). Returns the source and ID only,
-- never the text.
{{ config(tags=['ai']) }}
WITH redacted AS (
    SELECT 'NOTES.SUBJECT' AS source, note_id AS id, subject AS text FROM {{ ref('notes') }}
    UNION ALL SELECT 'NOTES.BODY_REDACTED', note_id, body_redacted FROM {{ ref('notes') }}
    UNION ALL SELECT 'CALLS.TRANSCRIPT_REDACTED', call_id, transcript_redacted FROM {{ ref('calls') }}
    UNION ALL SELECT 'IPS_PASSAGES.SECTION_REDACTED', file_name || ':' || section_index, section_redacted FROM {{ ref('ips_passages') }}
    UNION ALL SELECT 'CLIENT_PASSAGES.PASSAGE_TEXT', passage_id, passage_text FROM {{ ref('client_passages') }}
)
SELECT source, id
FROM redacted
WHERE {{ has_tax_id_pattern('text') }}
