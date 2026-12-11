{{ config(alias='HOUSEHOLDS', materialized='view', secure=true) }}
-- The secure view business roles read in front of HOUSEHOLDS_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_households_base') }}
