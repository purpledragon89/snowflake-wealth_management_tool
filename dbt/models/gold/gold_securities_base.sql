{{ config(alias='SECURITIES_BASE') }}
-- Public reference data: every security in the universe (README, Gold: Views). No household, so
-- its view has no row filter.
SELECT ticker, cik, company_name, security_type, asset_class, sector
FROM {{ ref('securities') }}
