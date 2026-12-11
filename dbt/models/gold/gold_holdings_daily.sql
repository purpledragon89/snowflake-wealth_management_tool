{{ config(alias='HOLDINGS_DAILY', materialized='view', secure=true) }}
-- The secure view business roles read in front of HOLDINGS_DAILY_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_holdings_daily_base') }}
