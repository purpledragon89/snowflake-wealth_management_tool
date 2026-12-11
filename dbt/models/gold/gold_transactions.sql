{{ config(alias='TRANSACTIONS', materialized='view', secure=true) }}
-- The secure view business roles read in front of TRANSACTIONS_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_transactions_base') }}
