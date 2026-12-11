{{ config(alias='ALLOCATION', materialized='view', secure=true) }}
-- The secure view business roles read in front of ALLOCATION_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_allocation_base') }}
