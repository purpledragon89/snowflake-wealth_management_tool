# Step 3 plan: silver and gold

Step 3 turns bronze into silver's clean entity tables and builds gold's secure views on them, as the README's [Silver](../README.md#silver) and [Gold](../README.md#gold) sections describe. This plan says how, and where building it showed that the README needs to change. The order of work is in [build-plan-step3.md](build-plan-step3.md).

The README stays the design of record. This plan doesn't repeat its tables and rules; it names the models that build them, the decisions the README leaves open, and the places where step 2's results change the design.

## What step 3 builds

- **Silver's staging views** for every bronze table and the Marketplace filings, and **silver's entity tables**, with every planted problem repaired and tested.
- **CRM history**, `CLIENTS_HISTORY` and `HOUSEHOLDS_HISTORY` (Decision 2).
- **Silver's AI enrichment:** `IPS_TERMS`, `IPS_PASSAGES`, the redacted `NOTES` and `CALLS`, and `CLIENT_PASSAGES` without approved outreach, which arrives with the review queue.
- **`FILINGS` and `FILING_CHUNKS`**, from the Marketplace listing, read in place.
- **Gold's batch tables and their secure views:** `HOUSEHOLDS`, `CLIENTS`, `ACCOUNTS`, `HOLDINGS_DAILY`, `TRANSACTIONS`, `PERFORMANCE_DAILY`, `ALLOCATION`, `FEES`, `SECURITIES`, `PRICES_DAILY`.
- **The `AML` schema's views** over the silver flags tables.
- **Governance hooks:** the `PII` tag and the row access policies applied by dbt, the test that every marked column carries its tag, and `GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS` with the test that no silver household is missing from it.
- **The end of the daily flow:** step 9 in step 2's flow, the silver and gold build after the day's files load.

## What it doesn't build

- **Streaming** (Decision 1): `TICKS`, `TRADES_INTRADAY`, `LATEST_PRICES`, `LIVE_HOLDINGS` and `ALERTS`, the producer, and the streaming bronze tables.
- **The AI layer:** search services, the semantic view, the agent, filing research in `AI`, drafting and the review queue.
- **The README's Getting started for step 3** is written once the build has run, as step 2's was.

## Decisions to make first

### 1. Streaming's gold tables wait for the streaming step

`LIVE_HOLDINGS` and `ALERTS` are Dynamic Tables over streamed ticks and trades, so they can't be built before the producer exists. Without them, step 3 has no alert table, and the Whitfield concentration story (Dana's Apple position over her statement's limit) has no alert to point to.

- **(a) Recommended: wait.** Step 3 builds everything an alert needs: each household's limit in `HOUSEHOLDS`, and each holding's weight in `HOLDINGS_DAILY`. The agent can answer "who is over their limit?" from those two views. `ALERTS` comes with streaming, as the README designs it.
- **(b)** Add an end-of-day concentration view to gold now, `CONCENTRATION_DAILY`, one row per household, stock and date. It's not in the README, and streaming's `ALERTS` would then overlap it.

**Decided 2026-12-10: (a), wait for streaming.**

### 2. CRM history is built from bronze, not by dbt snapshots

The README and the spec say dbt snapshots keep CRM history, and that "the backfill runs one business date at a time, so the six months of history are recorded the same way." That isn't what happened: `first_run` loaded all 126 days into bronze without running dbt, so a snapshot run now would see only today's values. A snapshot can't see the past.

But bronze already holds the history. Every CRM file after the first carries only the records that changed that day, each with its `updated_at`, and bronze keeps every file. So the history is a query over bronze.

- **(a) Recommended: an SCD type 2 model over bronze.** `CLIENTS_HISTORY` and `HOUSEHOLDS_HISTORY` take each record's versions in `updated_at` order, with `valid_from` the version's `updated_at` and `valid_to` the next one's. They rebuild from bronze at any time, so they're transient like the rest of silver, and they keep two changes in a day, which snapshots would collapse into one. Incremental, merging new versions on the key and `updated_at`.
- **(b)** Keep snapshots, and replay them once per business date with a variable that limits bronze to that date: 126 dbt runs for the backfill, and one more each day. Slower, and the history still couldn't be rebuilt without the replay.

**Decided 2026-12-10: (a), built from bronze,** into the history tables, with the current tables keeping deleted records marked inactive (`is_active = FALSE`). The README and spec now say so.

**Changed when written (2026-12-10): a table rebuilt each run, not incremental.** A new version ends the version before it, so a merge of the new rows alone would leave the old version's `valid_to` empty. The history is a few hundred rows (build plan, step 5).

### 3. How the gold views are built

The README says one macro generates every gold view from its model's YAML. Two ways to do that in dbt:

- **(a) Recommended: each view is its own dbt model,** a one-line call such as `{{ gold_view('households_base') }}`, materialized as a view with `secure: true`. The macro reads the base model's columns and their `pii` meta from the graph, wraps each marked column in its governance function with the row's `household_id`, and adds the `MY_HOUSEHOLDS` filter. Views show up in dbt's lineage and docs, the semantic view can `ref()` them, and a test can compare each view's columns with its base table's.
- **(b)** A post-hook on each base model that runs `CREATE SECURE VIEW`. Fewer files, but the views are invisible to dbt: no lineage, no tests, no `ref()`.

**Decided 2026-12-10: (a). Everything in silver and gold is created by dbt.** The one exception is `GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS`, which reads the mappings: dbt runs as the transform service, which can't read them, so SECURITYADMIN creates that view (Part B, Governance hooks).

dbt model names must be unique across schemas, so gold models are named `gold_<entity>` and `gold_<entity>_base`, with an alias giving the README's names (`HOUSEHOLDS`, `HOUSEHOLDS_BASE`).

### 4. When the flow builds silver and gold

- **(a) Recommended: once per flow run, after the last date loads.** `catch_up` loads every missed date, then runs one `dbt build` for silver and gold. With Decision 2(a), no model needs a build per date: incremental models take every new bronze row at once. A backfill of many days costs one build.
- **(b)** After every date. Gold would track each day as it loads, at the cost of one build per date, which would make a long catch-up slow.

Either way a failed silver test stops gold from building, and gold keeps its last good data, as the README says.

**Decided 2026-12-10: (a), once per run.** Gold and the AI layer are what the demo shows, and their tables keep their data between runs, so a demo needs nothing to run. The README's "How files get loaded" now says so.

### 5. Freshness checks the business date, not the wall clock

The spec's safeguard for a late or missing file is dbt source freshness, set to error. But source freshness compares a load timestamp with the current time, and here the files are generated and loaded in the same run, so they're always fresh. When the machine is off for a few days, they'd be stale until the run that loads them, which then makes them fresh. Either way it proves nothing.

- **(a) Recommended:** a singular dbt test instead, from the load audit. Every batch source has a `LOADED` file for every trading day from the history's start through the latest date in `PRICES_DAILY`. A missing day fails the silver build, so gold keeps the last complete day. dbt source freshness stays for the streaming tables, where the wall clock is the right measure.
- **(b)** Keep source freshness as the README says.

**Taken as recommended, 2026-12-10: (a).** Your answers didn't cover this one, so I went with the recommendation and changed the README and the spec's Safeguards table; say if you'd rather keep source freshness.

### 6. The AI enrichment runs on a sample first

`AI_EXTRACT`, `AI_PARSE_DOCUMENT` and `AI_REDACT` spend credits, once per document, because the models are incremental with full refresh disabled. The volumes: 27 policy statements, about 1,100 notes and emails, and about 270 call transcripts, then a few a day.

- **(a) Recommended:** build the AI models with a `sample` variable that limits each to a handful of rows (the Whitfield statement, five notes, five calls), check what each function returns, then run the rest. Each run needs your OK, as in step 2.
- **(b)** Run everything at once.

**Decided 2026-12-10: (a).** A sample for your review, then everything.

A full refresh of an AI model would pay again, so `full_refresh: false` is set on each, and resetting one is a deliberate `DROP` by hand.

## Order of work

Silver before gold, and the non-AI models before the AI ones, so the expensive part runs last on tables that are already tested. The steps are in the build plan.

## Part A: Before the models

- **Sector, in the universe seed** (decided 2026-12-10). A `sector` column, the GICS sector from Wikipedia's S&P 500 article at revision 1373104626, the same revision the replacements came from. All 97 companies are in it, and their CIKs match the seed's. ETFs have no sector. GICS is licensed, which the README's Caveats now say. No Marketplace probe is needed.
- **Each demo user is checked signed in, by hand** (decided 2026-12-10). The demo signs in as each user, so the checks of rows and masks per user are a checklist in the build plan, run the same way. `test_step3.sql` checks the objects, grants and policies as an admin.

## Part B: Silver

### Staging views

One per bronze table, as the README describes: they parse, type and clean, and don't join or deduplicate. Each reads the business date and file version from the file name with the macros step 2 built.

| View | Cleaning, from the spec's planted problems |
|---|---|
| `stg_crm__clients` | Dates in several formats; risk profile labels through `label_maps`, inlined as a `CASE`; phone in two fields to `+1` E.164; `op` and `updated_at` kept for history |
| `stg_crm__households`, `stg_crm__advisors`, `stg_crm__branches` | Dates; labels |
| `stg_crm__notes` | Typing only. The redacted copy is added in `NOTES`. |
| `stg_custodian__accounts` | Household ID variants to `HH-00045` |
| `stg_custodian__positions` | Money as formatted text, from 2026-06-02 |
| `stg_custodian__transactions` | Account number from two columns; trade date and Eastern time to one Mountain Time `TIMESTAMP_TZ`; sign from the type; ticker trimmed, uppercased, `-` for share classes |
| `stg_compliance__flags`, `stg_compliance__flag_transactions` | Compact transaction IDs restored. The bronze tables carry `AML_ONLY`, so the views do too. |
| `stg_phone__calls` | Typing only. The redacted copy is added in `CALLS`. |
| `stg_marketplace__filings`, `stg_marketplace__filing_items` | The universe's CIKs, 10-Ks only, from the listing's views |

Each rule is a macro (`clean_date`, `clean_money`, `clean_ticker`, `clean_household_id`, `clean_transaction_id`, `eastern_to_mountain`, `clean_phone`, `clean_percent`) with a dbt unit test giving it one row in every known format, including a trade time on each side of a daylight-saving change.

### Entity tables

As the README's Tables section lists them. What each model does beyond its staging view:

- **Only `LOADED` files count.** Every silver table joins its staging view to the load audit, as `PRICES_DAILY` does, through one macro, so a file cut short never reaches silver.
- **The latest version wins.** `QUALIFY ROW_NUMBER() OVER (PARTITION BY <key> ORDER BY _file_version DESC, _loaded_at DESC) = 1`, with the keys in the spec's "Keys and deduplication" table.
- **Incremental where the README says so:** `POSITIONS_DAILY` and `TRANSACTIONS` merge on their keys from rows loaded since the last run. The restated positions file (v2 of 2026-08-21, loaded with 2026-08-24) arrives later than its date, so the incremental filter is on `_loaded_at`, not business date.
- **`TRANSACTIONS`** maps old tickers to current ones through `ticker_aliases` on the trade date.
- **`POSITIONS_DAILY`** drops zero-quantity rows and derives price, average cost per share and unrealized gain as the spec gives them.
- **CRM tables** (`CLIENTS`, `HOUSEHOLDS`, `ADVISORS`, `BRANCHES`) keep each record's latest version, with deleted records kept and marked.
- **`SECURITIES`** from the universe seed, with its sector.
- **`FILINGS` and `FILING_CHUNKS`:** the last two 10-Ks per company, and Item 1A and Item 7 split into passages of about 512 tokens with `SPLIT_TEXT_RECURSIVE_CHARACTER`, each carrying ticker, CIK, filing date, item and position.

### CRM history

`CLIENTS_HISTORY` and `HOUSEHOLDS_HISTORY`, as Decision 2(a) describes: one row per version, with `valid_from`, `valid_to` and `is_current`. A delete closes the record's last version. A test checks that versions don't overlap and that each record has exactly one current version.

### AI enrichment

As the README's AI enrichment section describes, run on `AI_WH` through dbt's per-model warehouse setting, incremental with full refresh disabled, and permanent tables.

- **`IPS_TERMS`:** `AI_EXTRACT` over new PDFs from the documents stage's directory table, then `clean_percent` on the allocation. Tested: each statement's target allocation adds up to 100%, and the Whitfield statement's limit matches what the generator wrote.
- **`IPS_PASSAGES`:** `AI_PARSE_DOCUMENT` in layout mode, split at the `##` headings, `AI_REDACT`, latest version per household only.
- **`NOTES` and `CALLS`:** `AI_REDACT`, then the pattern pass for tax ID formats. The original is tagged `UNREDACTED_TEXT`. Tested: the pattern test returns no tax ID in any redacted text, and every planted value (the generator knows which rows have one) is gone.
- **`CLIENT_PASSAGES`:** redacted notes, call transcripts and statement passages, split to about 512 tokens, with household, document type and date. Approved outreach joins it with the review queue.

### Tests

The README's "How silver proves the data is clean", set to error:

- `not_null` on every cleaned column; `accepted_values` on codes; `unique` on keys; `relationships` on IDs.
- **Positions reconcile:** for each account and ticker, a day's quantity is the prior trading day's plus that day's buys and sells, and cash is the prior day's plus the sum of that day's amounts.
- **Derived price within a cent** of `PRICES_DAILY`, and cash at 1.00.
- **Fees charged match fees due** (in gold, Part C).
- **Every business date loaded** (Decision 5).
- **No household is unmapped:** every active household in `SILVER.HOUSEHOLDS` is in `GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS`, with an advisor who has a branch.
- **Every marked column carries its tag**, from `INFORMATION_SCHEMA.TAG_REFERENCES`, and every silver table with household data carries `HOUSEHOLD_ROWS`.

### Governance hooks

- **Tags:** each sensitive column has `meta: {pii: TAX_ID}` (or another value) in its model's YAML. A post-hook macro sets `GOVERNANCE.TAGS.PII` on each, and the test above checks them.
- **Row access:** a post-hook attaches `HOUSEHOLD_ROWS` to silver tables with `household_id`, and `AML_ONLY` to the flags tables. The macro checks `POLICY_REFERENCES` first, because an incremental table keeps its policy and adding it twice fails.
- **`MAPPED_HOUSEHOLDS`:** a SECURITYADMIN script, `snowflake/silver/mapped_households.sql`, a view over the mappings only, granted to the transform service for the test. Changed when written: this was `UNMAPPED_HOUSEHOLDS`, a view over `SILVER.HOUSEHOLDS`, which would have needed SECURITYADMIN to keep a grant on a table dbt replaces every run (build plan, step 6).

## Part C: Gold

### Base tables and views

Each README view is a `_BASE` table plus a secure view generated by the macro (Decision 3). Rebuilt each run, except `HOLDINGS_DAILY`, `TRANSACTIONS` and `PERFORMANCE_DAILY`, which are incremental.

- **`HOUSEHOLDS`:** the concentration limit is the latest statement's from `IPS_TERMS`, otherwise 10%, with a `limit_source` column saying which. Latest AUM from `HOLDINGS_DAILY`.
- **`HOLDINGS_DAILY`:** quantity from `POSITIONS_DAILY`, close from `PRICES_DAILY`, cash at 1.00, weight in household.
- **`PERFORMANCE_DAILY`:** the README's time-weighted daily return, net flows of deposits minus withdrawals at the end of the day, period returns linked by `EXP(SUM(LN(1 + r)))` over the window. The first day has no return.
- **`ALLOCATION`:** actual weight by asset class against the statement's target, otherwise the model portfolio's.
- **`FEES`:** fee due from the fee seed on the household's assets at the previous close before each quarter's first trading day, the same rule as `fees.py`, against the sum of the household's `FEE` transactions. In the history: the quarters starting 2026-04-01 and 2026-07-01.
- **`SECURITIES` and `PRICES_DAILY`:** public reference data, plain views with no filter.

### Tests

- Every gold table with client data has `household_id` (the tag-based policy skips a table without one).
- Each view's columns match its base table's, and each marked column is wrapped in its function.
- Fees charged equal fees due, to the cent.
- Returns: a household with no flows has a daily return equal to its change in value; period returns link.
- Concentration inputs: the generator plants six concentrated households, the Whitfields among them, each holding one stock at 16% to 26% of its assets. Each of them has a stock over its limit on the history's first day. Other households can drift over 10% with the market, so the test doesn't require the six to be the only ones. The Whitfield limit comes from its statement.

## Part D: The daily flow

Step 9 of step 2's flow, as Decision 4 places it: `dbt build --select silver gold aml` as the transform service, after the last date loads. The AI models build in the same run but only on new rows; with `NOTES_MODEL` unset, notes and calls don't exist and their models build empty. `first_run` ends with the same build.

## Part E: Tests

- **dbt:** the tests above, and the unit tests on each cleaning macro.
- **pytest:** the flow's new task, stubbed.
- **`snowflake/tests/test_step3.sql`**, throwaway, as step 2's: the objects exist with the right owner, tags and policies, and business roles can't see any `_BASE` table, or anything in silver.
- **A signed-in checklist** for each demo user's rows and masks through the gold views (Part A).

## Docs to update once the decisions are made

- **Done 2026-12-10, for your review:** README, a new "The demo" section; Silver's seeds, CRM history, completeness test and transient-table row; "How files get loaded", building once per run; Gold, views as dbt models; the security master row and the sectors caveat. Spec: the CRM paragraph, keys table, Safeguards table and the universe's `sector` field.
- **README, Getting started:** step 3, once it has run.
- **Step 2's design plan,** the flow's step 9.
