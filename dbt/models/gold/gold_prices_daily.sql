{{ config(alias='PRICES_DAILY', materialized='view', secure=true) }}
-- The secure view business roles read in front of PRICES_DAILY_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_prices_daily_base') }}
