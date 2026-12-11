{{ config(alias='ACCOUNTS', materialized='view', secure=true) }}
-- The secure view business roles read in front of ACCOUNTS_BASE, generated from its YAML (macros/gold_view.sql).
{{ gold_view('gold_accounts_base') }}
