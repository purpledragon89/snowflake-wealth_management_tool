{{ config(alias='CLIENTS', materialized='view', secure=true) }}
-- The secure view business roles read in front of CLIENTS_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_clients_base') }}
