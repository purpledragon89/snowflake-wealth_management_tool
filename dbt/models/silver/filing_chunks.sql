-- Item 1A and Item 7 of each filing in FILINGS, split into passages of about 512 tokens for the
-- filing research search (README, Silver). 2,000 characters is about 500 tokens of English; the
-- splitter breaks at paragraphs, then lines, then sentences, with 200 characters of overlap so a
-- passage keeps its context. Each passage carries ticker, CIK, filing date, item and position.
--
-- Oversized items (build plan, step 7). Thirteen Item 7s run from 1.0 to 3.1 million characters,
-- where the longest normal item is under a million: the listing's split most likely swallowed the
-- rest of the filing. Each passage carries its item's length and two flags:
--   * item_oversized: the item is over filing_item_flag_chars (1,000,000);
--   * item_truncated: the item is over filing_item_max_chars (1,500,000), and only its first
--     1,500,000 characters are split. An item starts with its own section, so the cut drops the
--     swallowed tail, not the MD&A.
SELECT
    f.ticker,
    f.cik,
    f.adsh,
    f.filed_date,
    f.fiscal_year,
    i.item,
    i.item_length,
    i.item_length > {{ var('filing_item_flag_chars') }}  AS item_oversized,
    i.item_length > {{ var('filing_item_max_chars') }}   AS item_truncated,
    c.index                                         AS chunk_index,
    c.value::VARCHAR                                AS chunk_text,
    f.adsh || ':' || i.item || ':' || c.index       AS chunk_id
FROM {{ ref('filings') }} AS f
JOIN {{ ref('stg_marketplace__filing_items') }} AS i ON i.adsh = f.adsh,
LATERAL FLATTEN(
    INPUT => SNOWFLAKE.CORTEX.SPLIT_TEXT_RECURSIVE_CHARACTER(
        LEFT(i.item_text, {{ var('filing_item_max_chars') }}), 'none', 2000, 200)
) AS c
