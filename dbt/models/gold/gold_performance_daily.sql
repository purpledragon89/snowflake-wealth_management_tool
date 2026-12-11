{{ config(alias='PERFORMANCE_DAILY', materialized='view', secure=true) }}
-- The secure view business roles read in front of PERFORMANCE_DAILY_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_performance_daily_base') }}
