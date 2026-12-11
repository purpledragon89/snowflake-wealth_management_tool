{{ config(alias='FEES', materialized='view', secure=true) }}
-- The secure view business roles read in front of FEES_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_fees_base') }}
