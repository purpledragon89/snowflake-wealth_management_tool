-- Flags, as a warning, each filing item over filing_item_flag_chars (1,000,000 characters): the
-- listing's split most likely swallowed the rest of the filing (build plan, step 7). Thirteen Item
-- 7s were over it at the first build, from seven original universe companies the step 2 probe
-- never held to this limit: BLK, BRK-B, COF, CAT, BAC, GS and AXP. FILING_CHUNKS splits only an
-- item's first filing_item_max_chars (1,500,000). A warning, so dbt reports the count each build
-- and a change in it shows; it never fails the build.
{{ config(severity='warn') }}
SELECT f.ticker, f.fiscal_year, i.item, i.item_length,
       i.item_length > {{ var('filing_item_max_chars') }} AS truncated_for_search
FROM {{ ref('filings') }} AS f
JOIN {{ ref('stg_marketplace__filing_items') }} AS i ON i.adsh = f.adsh
WHERE i.item_length > {{ var('filing_item_flag_chars') }}
