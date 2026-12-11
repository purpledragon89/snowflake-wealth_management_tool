{{ config(alias='SECURITIES', materialized='view', secure=true) }}
-- The secure view business roles read in front of SECURITIES_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_securities_base') }}
