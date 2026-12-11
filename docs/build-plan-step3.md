# Step 3 build plan

This is the order in which step 3 gets built: silver's staging views and entity tables, CRM history, the AI enrichment, gold's tables and secure views, and the end of the daily flow. The design behind each piece is in [plan-step3-silver-gold.md](plan-step3-silver-gold.md). This file says only what gets built, how it's tested, and when it touches something outside this machine.

## How we work through it

- **One step at a time.** I build a step, run its tests, and stop. I report what I built, the test results, and anything that changed the design plan. The next step starts when you approve it.
- **Nothing runs against the `wealth_admin` account without your OK.** Each step says what it would run. You run the account commands and paste the results.
- **Every step is tested.** dbt tests and unit tests for the models, pytest for Python, and the throwaway `snowflake/tests/test_step3.sql` for objects, owners, tags, policies and grants.
- **Nothing generated is committed.** dbt's build folders stay in `.gitignore`.

## Before this plan

- Step 2 is loaded: `first_run` has finished, the mappings are loaded, and `run_step2.sh --test-only` passes (all checks, 2026-12-10).
- **The AI text was written by `first_run`.** `NOTES_MODEL` was set while it ran, so it wrote and loaded notes and calls for all 126 dates with `claude-sonnet-4-5`: 1,085 notes and emails (307 phone, 304 meeting, 256 sent and 218 received emails), and 269 call transcripts (146 inbound, 123 outbound). `wealth notes` and `wealth calls` re-use a date's file when one exists, so they'd write nothing new. Reviewed 2026-12-10, all of it:
  - Every note and call has text, notes run 38 to 99 words and calls 364 to 1,116, every email has a subject and no other note does, and no text has a leftover `{{PII}}` placeholder, markdown or "as an AI".
  - 20 notes and 18 calls carry a tax-ID-like number, the planted PII step 8 must redact.
  - Two things to know, not fixed: seven received emails repeat another household's email word for word (a generic "I wanted to touch base" email to the same advisor), and the model sometimes adds figures its prompt didn't give, such as "up about eight percent year-to-date". The text is synthetic, so neither is wrong data, but the agent may quote such a figure.
- The design plan's six decisions are answered (2026-12-10).

## The steps

| # | Step | Runs where | Your OK needed for |
|---|---|---|---|
| 1 | Sector column in the universe seed | This machine | Nothing, but it waits for `first_run` to finish |
| 2 | Cleaning macros and their unit tests | This machine | Nothing |
| 3 | Staging views for every bronze table | Account | `dbt build --select staging` |
| 4 | Silver entity tables, except AI and history | Account | `dbt build` of those models |
| 5 | CRM history | Account | `dbt build` of the two history models |
| 6 | Governance hooks and `MAPPED_HOUSEHOLDS` | Account, as transform and SECURITYADMIN | The SECURITYADMIN script, then `dbt build` |
| 7 | Filings and filing passages | Account | `dbt build` of the filing models |
| 8 | AI enrichment, on a sample, then in full | Account, with AI | Each run that spends credits |
| 9 | Gold base tables and the view macro | Account | `dbt build --select gold` |
| 10 | Gold calculations: performance, allocation, fees | Account | `dbt build` |
| 11 | AML views | Account | `dbt build --select aml` |
| 12 | The daily flow's build task | This machine, then account | One `daily_batch` run |
| 13 | README and spec updates | This machine | Your review, one section at a time |

### 1. Sector column in the universe seed

**Done 2026-12-10.** 97 companies in eleven sectors, from Information Technology (26) to Energy and Materials (one each); the four ETFs have none. The first five columns of every row are unchanged. pytest: 278 pass, including the new sector tests.

- **Builds:** a `sector` column in `universe.csv`, after `asset_class`, from Wikipedia's S&P 500 article at revision 1373104626 (prepared 2026-12-10: all 97 found, CIKs match); `universe.py` reads and checks it; the seed's YAML tests it.
- **Waits for `first_run`,** because the running flow reads the universe file each day with the old reader, which rejects a new column.
- **Tests:** pytest: every company has one of the eleven GICS sectors, no ETF has one, the counts by sector are the ones reviewed, and a row with no sector, an unknown one, or an ETF with one is rejected. The seed's YAML: `accepted_values` on the eleven sectors.
- **Done when** the tests pass. `dbt seed` reloads it with step 3's first build.

### 2. Cleaning macros

**Done 2026-12-10.** All six macro tests pass on the warehouse, with step 3's build.

- **Builds:** `dbt/macros/cleaning/`, documented in `_cleaning.yml`:
  - `dates_and_times.sql`: `clean_date`, `clean_time`, `utc_to_mountain`, `eastern_to_mountain`.
  - `values.sql`: `clean_money`, `signed_amount`, `clean_percent`.
  - `identifiers.sql`: `clean_ticker`, `clean_household_id`, `clean_transaction_id`, `account_number`, `clean_phone`, `clean_label`.
- **Loose, not strict (your call, 2026-12-10).** Each macro reads every reasonable way of writing its value, not only the planted formats: dates such as `9/8/2026`, `September 8, 2026` and `8 Sep 2026`; times such as `9:30` and `2:15 PM`; money such as `$12,34.00`, `(1,234.50)` and `USD 1234.5`; `50 percent` and `Fifty-Five Percent`; `BRK B` and `$NVDA`; `HH 045`; a two-part account number without its dash; a phone number with the area code in the number field. Labels are matched with case, spaces and punctuation ignored, so `label_maps` needs only variants that differ in their letters. NULL is left for values that can't be read, such as `02/30/2026`, and for ambiguous percentages: a bare `50` could be 50% or 5,000%.
- **Tests:** six singular tests in `dbt/tests/cleaning/`, each feeding its macros the planted formats, other reasonable ones, and values they must reject, from inline `VALUES`. dbt's own unit tests test models, not macros, so these are data tests that need no model. They cover each side of the 2026-03-08 and 2026-11-01 daylight-saving changes; 03:30 Eastern on 2026-03-08, when New York has changed and Denver hasn't; the repeated hour on 2026-11-01, as two offsets; and `clean_label` against every row of the seed. The first run caught a wrong expected value in the test (06:00 UTC on 2026-03-09 is already daylight time in Denver), not a fault in the macro.
- `TIMESTAMP_TZ_FROM_PARTS` with `America/New_York` converts Eastern time, so the result never depends on the session's time zone. A UTC timestamp with no offset is read as UTC, because every source writes UTC.

### 3. Staging views

**Done 2026-12-10.** 137 of 137 pass: 11 views, their tests and the six macro tests, while `first_run` was still loading (through 2026-07-13 at the time). The build selected only the new views and tests, and wrote to its own target folder, so nothing `first_run` uses was touched. The views read bronze live, so the full build in step 4 tests the whole history.

- **Builds:**
  - `models/staging/crm/`: `stg_crm__clients`, `__households`, `__advisors`, `__branches`, `__notes`; `phone/`: `stg_phone__calls`; `custodian/`: `stg_custodian__accounts`, `__positions`, `__transactions`; `compliance/`: `stg_compliance__flags`, `__flag_transactions`. Each has a YAML file with descriptions, tests and `config.meta.pii` on its sensitive columns.
  - `macros/file_name.sql`: `file_columns()`, the business date, version and source row every view carries, and `sent()`, blank text as NULL.
  - `tests/generic/cleaned_when_sent.sql`: for a column a source may leave out, a cleaned value whenever one was sent. It joins each staging row to its bronze row by file and row number, and returns only those keys.
- **Tests:** `not_null` on every column a source always sends, `cleaned_when_sent` on the optional ones (KYC verification date; a transaction's ticker, quantity and price), and `accepted_values` on every code.
- **Rows at the build:** 364 client records, 115 household, 738 notes, 180 calls, 372 account rows, 505,888 position rows, 14,414 transactions, 5 flags and 16 flag links.

### 4. Silver entity tables

**Done 2026-12-10,** with steps 5 to 7 in one build over all 126 days: 273 of 283 passed. The one failure was step 7's `filings_cover_the_universe`, and the 9 skipped were what depends on it (step 7). `universe` needed `dbt seed --full-refresh --select universe` once, because a plain seed doesn't add step 1's new column to an existing table.

- **Builds:**
  - `macros/loaded_files.sql`: `only_loaded(source, entity)`, a `WHERE` clause keeping rows from files the load audit marks `LOADED`.
  - `SECURITIES`: the universe seed, with `sector`. It builds only after step 1 adds the column.
  - `BRANCHES`, `ADVISORS`, `HOUSEHOLDS`, `CLIENTS`: each record's latest version, the latest `updated_at` first. A delete repeats the full record, so a deleted record keeps its last values with `is_active` false. Each also carries `changed_on`, the business date of the file with the latest version.
  - `ACCOUNTS`: each account's latest record, the latest file first, then `updated_at` (the spec's keys table). The first file holds every open account, later files only those opened or closed that day.
  - `POSITIONS_DAILY`: incremental, `delete+insert` on `business_date`. Each file is a full snapshot, so a date's rows all come from its latest loaded version, and the restated v2 replaces the whole date. The filter is on when a file was loaded, so v2 of 2026-08-21 is picked up after 2026-08-24 is in. Zero quantities are dropped. Adds `price`, `avg_cost_per_share`, `unrealized_gain` and `is_cash`.
  - `TRANSACTIONS`: incremental, merging on `transaction_id`, the latest file first. Old tickers are mapped through `ticker_aliases` on the business date, with `valid_to` the last date a mapping applies, as the spec says.
  - Both incremental tables carry the account's `household_id`, for the row access policy (step 6) and gold.
- **Tests:**
  - **Keys and links:** `unique` and `not_null` on each key, and on positions' business date, account and ticker together (a new generic test, `unique_combination`). `relationships`: clients to households and advisors, households to advisors, branches and the fee seed's tiers, advisors to branches, accounts to households and clients, positions and transactions to accounts and securities (cash excepted). Staging already tests every code, so these tables don't repeat it.
  - **`positions_reconcile_with_transactions`:** for each account and ticker, a day's quantity is the prior trading day's plus buys minus sells, and cash is the prior day's plus the day's signed amounts. A position missing on either day counts as zero, which covers closed positions, new accounts and closed accounts. The first date is the starting point.
  - **`positions_price_matches_close`:** the derived price is within a cent of `PRICES_DAILY`'s close, and cash is at 1.00.
  - **`positions_daily_latest_version`:** every date with a loaded positions file is there, all from its latest loaded version.
  - **`positive`** (new generic test): no zero or negative quantity.
  - **`every_business_date_loaded`** (Decision 5): each of the 13 batch source entities has a `LOADED` file for every date in `PRICES_DAILY` from the history's start.
  - **`custodian_dates_match_file`:** each positions and transactions row's date matches its file's, because `POSITIONS_DAILY` keys on the file's date.
  - **`accounts_client_in_household`:** an account held by one client belongs to that client's household. This one isn't in the README; it's there because a disagreement would show an account to the wrong advisor.
- **Waits for `first_run`,** because of a clash found while writing it. The flow's `record_closes` runs `dbt build --select … prices_daily` for each date, and dbt's default test selection also runs every test that touches a selected model, including two of this step's: `every_business_date_loaded` and `positions_price_matches_close`. They'd run mid-history, before the day's other files or `POSITIONS_DAILY` exist, and stop `first_run`. The fix:
  - Those two tests carry an `after_load` tag, set in each file.
  - `dbt_runner.record_closes` adds `--exclude tag:after_load`, with a pytest for the arguments. With it, `dbt ls` shows `record_closes` selecting exactly step 2's seven price tests, as now.
  - A dbt test written later that reads `PRICES_DAILY` and another source's table gets the tag too.
  - The other selection modes don't work: `cautious` drops step 2's every-trading-day and universe tests, and `buildable` drops the first and keeps `every_business_date_loaded`.
- **Moved into `dbt/` 2026-12-10,** after `first_run` finished, with gold (steps 9 and 10) and step 1:
  - Every file from the scratch copy except `universe.csv` and `_seeds.yml`, where `dbt/` has step 1's sector column; the model portfolio seed's YAML was added to `dbt/`'s.
  - `dbt_runner.record_closes` now passes `--exclude tag:after_load`, with `tests/test_dbt_runner.py` checking the command. `dbt ls` on `dbt/` shows it selecting only the price and Yahoo models and tests.
  - `pipeline/tests/test_model_portfolios.py` added. All 278 pytest pass, and `dbt/` parses.
- **Next, with your OK:** the first two commands of "Build order", at the end of this file, which build steps 4 to 7 together and step 3's staging tests again, now over all 126 days.
- **Done when** the build passes on the 126 history days.

### 5. CRM history

**Done 2026-12-10,** with step 4's build.

- **Builds:**
  - `macros/crm_history.sql`: `crm_history(staging_model, crm_entity, key, columns)`, used by both models.
  - `CLIENTS_HISTORY` and `HOUSEHOLDS_HISTORY` (Decision 2):
    - one row per record and `updated_at`, from loaded files only, with the latest file winning if a version arrives twice;
    - `valid_from` is the version's `updated_at`, `valid_to` the next one's (exclusive, empty for the current version), plus `version_number`, `is_current` and `changed_on`;
    - a delete repeats the full record, so it's the record's last version, with `is_active` false, as `CLIENTS` keeps it.
  - **A table rebuilt each run, not incremental** as Decision 2(a) said. A new version changes the previous version's `valid_to`, which an append or a merge on the new rows wouldn't update, and the whole history is a few hundred rows.
- **Tests:**
  - `valid_history` (a new generic test), on each model: no two versions start together, each ends where the next begins, and exactly one per record is current, with no end.
  - `crm_history_current_matches`: each current version agrees with `CLIENTS` and `HOUSEHOLDS` on the fields gold uses and on `updated_at`, and no record is in one but not the other.
  - `crm_history_has_every_version`: every record at every `updated_at` in a loaded CRM file is one history row and nothing else is there; and a record's versions arrive in `updated_at` order. The planned check that an unchanged record has one version from 2026-03-09 is covered by the first half.
  - `relationships` from client versions to households, `not_null` on keys, risk profile and `valid_from`; tax ID and date of birth marked PII.
- **Done when** the build passes.

### 6. Governance hooks

**Done 2026-12-10.** `run_step3.sh` made `MAPPED_HOUSEHOLDS`; step 4's build applied the tags and policies; `governance_applied` and `unmapped_households_is_empty` pass; `test_step3.sql` passed its 8 checks on silver, with the gold and AML checks waiting for those builds.

- **Builds:**
  - `macros/governance.sql`: `apply_governance()`, a post-hook on every model (set in `dbt_project.yml`).
    - It tags each column the YAML marks `config.meta.pii` with `GOVERNANCE.TAGS.PII` and that value, on views and tables.
    - On a silver table, it attaches `AML_ONLY` on `flag_id` to `AML_FLAGS` and `AML_FLAG_TRANSACTIONS`, and `HOUSEHOLD_ROWS` on `household_id` to any other table with that column. It checks `POLICY_REFERENCES` first and attaches only when none is there, so a rerun changes nothing, and it fails if a different policy is attached. Gold tables get theirs from the GOLD schema's tag.
    - `governed_models()` lists the models it governs, for the test's dependencies. The test fails at compile time if a model marks PII and isn't listed. Checked against the manifest: the 20 models that mark PII, and the 5 silver tables with only a row policy.
  - `snowflake/silver/mapped_households.sql`, as SECURITYADMIN, run by a new `snowflake/run_step3.sh` (`--test-only` runs just the test):
    - `GOVERNANCE.AUDIT.MAPPED_HOUSEHOLDS`, a secure view over the mappings only: each household with a primary advisor in `ADVISOR_HOUSEHOLD`, and whether that advisor has a branch in `ADVISOR_BRANCH`. Household and advisor IDs only, which the transform service already reads in the CRM. Granted to the transform service.
    - **Changed when written,** from the design plan's `UNMAPPED_HOUSEHOLDS`, a SECURITYADMIN view over `SILVER.HOUSEHOLDS`. That view needed SECURITYADMIN to hold `SELECT` on a table dbt replaces on every run, in a managed-access schema where the transform service can't grant, so the grant would have rested on `copy_grants` surviving each rebuild, which Snowflake's docs don't settle. Now SECURITYADMIN reads only what it owns, and the comparison with silver is the dbt test's. It also means the view exists before the first dbt build. The README's audit section still describes the old view; step 13 updates it.
- **Tests:**
  - `tests/governance/governance_applied`: every column marked PII in the YAML carries its tag, read from `TAG_REFERENCES_ALL_COLUMNS`. Every silver table with `household_id` carries `HOUSEHOLD_ROWS`, and the two flags tables carry `AML_ONLY`, read from `POLICY_REFERENCES`. It skips a model not built yet.
  - `tests/governance/unmapped_households_is_empty`: every active household in `SILVER.HOUSEHOLDS` is in `MAPPED_HOUSEHOLDS`, with an advisor who has a branch. It reads the view through a new `governance_audit` source.
  - `snowflake/tests/test_step3.sql` (40 checks; each SKIPs until its object is built):
    - no business role reads `SILVER.CLIENTS`;
    - the advisor, branch manager and compliance read five gold views, and no `_BASE` table, nor the AML views;
    - the AML officer reads the three AML views and no gold view;
    - the transform service reads `MAPPED_HOUSEHOLDS` and compliance doesn't;
    - the transform service owns everything in SILVER, GOLD and AML, and SECURITYADMIN owns the audit view.
- **Done when** the build, `governance_applied`, `unmapped_households_is_empty` and `test_step3.sql` pass.

### 7. Filings

**Done 2026-12-10.** `FILING_CHUNKS` holds 59,917 passages; `filing_items_oversized` warns on its 13 items, as designed. No model calls: the only Cortex function is the text splitter.

- **The first build failed `filings_cover_the_universe` for seven companies,** so dbt skipped `FILING_CHUNKS`. BLK, BRK-B, COF, CAT, BAC, GS and AXP each have two 10-Ks with both items, but 13 of their Item 7s run from 1.0 to 3.1 million characters; the longest normal item is 977,000. The step 2 probe held only the 14 replacements to its million-character ceiling, so these original companies were never checked against it, and the test was stricter than the rule the universe was chosen by. The oversized items held 24.8M of the 105M characters the search would embed.
- **Decided 2026-12-10: flag them, and cap what search reads at 1.5 million characters.**
  - Two project variables: `filing_item_flag_chars` (1,000,000) and `filing_item_max_chars` (1,500,000).
  - `FILING_CHUNKS` splits only an item's first 1,500,000 characters, and each passage carries `item_length`, `item_oversized` and `item_truncated`. An item starts with its own section, so the cut drops the swallowed tail. 8 of the 13 are cut.
  - `filings_cover_the_universe` keeps the rule the universe was chosen by: two 10-Ks, both items over 5,000 characters. It now passes, checked read-only.
  - New `filing_items_oversized`, a warning, not a failure: it lists the 13, so each build reports the count.
  - `filing_chunks_fit_search` also checks the flags and that no item's passages run past the cap.

- **Builds:**
  - `stg_marketplace__filings`: the universe's 10-Ks filed by `DEMO_TODAY`, one per accession number.
  - `stg_marketplace__filing_items`: Items 1A and 7 of those filings, the longest text where the listing has more than one.
  - `FILINGS`: each company's two latest 10-Ks, with each item's length.
  - `FILING_CHUNKS`: the two items split with `SPLIT_TEXT_RECURSIVE_CHARACTER` at 2,000 characters with 200 of overlap, about 512 tokens, keyed `adsh:item:index`.
- **Tests:**
  - `filings_cover_the_universe`: each of the 97 companies has two 10-Ks, each with Items 1A and 7 over 5,000 characters, and none over a million.
  - `filing_chunks_fit_search`: no chunk over 2,000 characters or empty, and every item has chunks.
  - Keys, accepted items, and chunks linked to filings.
- **If a company falls short,** the listing doesn't carry two 10-Ks with both items for it. I'll report which, and the fix is the test's expectation, not the data.
- **Done when** the build passes.

### 8. AI enrichment

**Done 2026-12-10.** After the fixes below, the AI models and every redaction test pass over the full history: 1,085 notes, 269 calls, 27 statements and 1,888 passages. Each AI model and test is tagged `ai`, so a build of silver without AI leaves them out.

- **Builds,** each on `AI_WH`, a permanent table, incremental and append-only with full refresh disabled, so each document is read once:
  - **`IPS_TERMS`** (written early, below).
  - **`IPS_PASSAGES`:** each statement PDF through `AI_PARSE_DOCUMENT` in layout mode, split at its headings into sections of at most 3,000 characters, each redacted. Every version kept.
  - **`NOTES`:** each note's latest version, body redacted. The subject gets the pattern pass only.
  - **`CALLS`:** each transcript cut at line breaks into pieces of about 2,000 characters, because a transcript runs to about 1,100 words and `AI_REDACT` returns at most 1,024 tokens. Each piece is redacted and the pieces rejoined, so a value on one line is always seen whole.
  - **`CLIENT_PASSAGES`:** what the client documents search will index. A note is one passage; calls and each household's latest statement are split at 2,000 characters. No AI calls, so it can be fully refreshed. A post-hook drops a statement's passages once a newer one replaces it.
  - **`macros/redaction.sql`:** `AI_REDACT`, then a pattern pass for account numbers, which `AI_REDACT` has no category for, and for phone numbers and tax IDs in every format the generator writes. Each pattern runs twice, because a match uses up the character after it: of two numbers one space apart, the first pass gets only the first.
  - The unredacted columns (`body`, `transcript`, `section_text`) are tagged `UNREDACTED_TEXT`.
- **Then, with your OK each time:**
  1. The sample, `--vars '{ai_sample: true}'`: the Whitfield statement, five notes and five calls, those with a long run of digits first, which are the ones with planted PII. I read what each function returned.
  2. The rest: the same command without the variable. The sample's rows are kept, not redone.
- **Tests:**
  - `redact_patterns_cases` (in `tests/cleaning`, no AI): 13 cases, each format and two in a row redacted, dates, times and amounts left alone. Simulated offline, all pass.
  - `redacted_text_has_no_tax_id_pattern`: across both notes columns, calls, statement sections and passages.
  - `redacted_text_has_no_planted_pii`:
    - Checks each note, call and client passage against its own client's tax ID, phone number, household account numbers and date of birth.
    - Numbers are compared as digits within each run of digits and separators; dates of birth in the three formats the generator writes.
    - It fails if no original holds any of these, since then it would check nothing.
    - It returns IDs and the kind of value only, never text.
  - `client_passages_cover_sources`: every note and call has passages, each household's latest statement does and no older one, and no call or statement passage is over 2,000 characters.
  - `ips_terms_read_correctly`, and keys, links and `not_null` on the redacted columns.
- **A risk the sample will show:** dates of birth have no pattern pass, so they rely on `AI_REDACT` alone. If one gets through, the fix is to replace the note's own client's date of birth in its three formats, which is exact because the client is known.
- **The first sample run, 2026-12-10:** notes, calls and statement parsing built and passed (5 notes, 5 calls, 7 statement sections). Two failures, both fixed without another AI call, checked with read-only queries as the transform service:
  - **`max_position_pct` was NULL.** Asked for the limit "exactly as written", the model returned the PDF's phrase, "10% of household assets", which `clean_percent` doesn't read. `IPS_TERMS` now takes the percentage out of the phrase first; on the stored answer it reads 10.
  - **`IPS_TERMS` split in two,** so that fix, and any later one, costs no call: `IPS_EXTRACTIONS` stores each PDF's raw answer (incremental, one call per PDF), and `IPS_TERMS` is a view that reads the terms out of it. Building it replaces the old table, so Whitfield's statement is extracted once more.
  - **`CLIENT_PASSAGES`' post-hook failed with "Unsupported subquery type".** Snowflake rejects an `IN` subquery that uses a window function (`QUALIFY`) over a table with a row access policy, and `IPS_PASSAGES` has `HOUSEHOLD_ROWS`. A plain `IN` subquery, a scalar subquery, and a join to a `QUALIFY` subquery all work. The post-hook now finds replaced statements with a self-join, and `client_passages_cover_sources`, which had the same shape, uses joins. Only those two places had it.
  - **A duplicate bug,** found on the way: the statements' latest-file subquery returned one row per section, so the join repeated each passage once per section (49 rows for 7). The model now picks the latest statement's sections with a window on the sections themselves. `CLIENT_PASSAGES` needs one full refresh to drop the duplicates; it makes no AI calls.
- **The sample's output, read 2026-12-10, after the fixes passed (3 models, 30 tests):**
  - Every planted value in the sample was redacted: account numbers with dashes and without, a `+1` phone number, tax IDs spaced and unspaced, and dates of birth in ISO and `MM/DD/YYYY` form. The `Month D, YYYY` form wasn't in the sample; `redacted_text_has_no_planted_pii` checks it in the full run.
  - Names became `[NAME]`; dollar amounts, tickers and percentages stayed. Each call has as many lines after redaction as before, so the pieces rejoin correctly.
  - `AI_REDACT` labels a tax ID `[NATIONAL_ID]`, so the pattern pass now uses that label too, not `[TAX_IDENTIFIER]`.
  - `AI_EXTRACT` returned the planted allocation forms as written ("thirty percent", "0.15", "5%"), and the rules read them; the restriction and the limit were right. `AI_PARSE_DOCUMENT` kept the headings and the allocation table.
  - **Subjects keep surnames** (pattern pass only). Decided 2026-12-10: only the household's own advisors and compliance see those passages.
- **The full run, 2026-12-10:** 57 of 58 passed in under three minutes, `ips_terms_read_correctly` on every statement among them. `redacted_text_has_no_planted_pii` found one leak:
  - `AI_REDACT` missed a date of birth written "June 11, 1966" in a meeting note (`NT-000572`), with no "date of birth" wording near it. It caught the other seven dates written with the month name.
  - **Fix: `redact_known_birth_dates`,** a post-hook `UPDATE` on `NOTES` and `CALLS` that replaces every date of birth in the row's household with `[DATE_OF_BIRTH]`. As a post-hook it reaches rows already stored without an AI call, and a rerun changes nothing.
    - `birth_date_pattern` builds one expression per date covering the common forms, any capitalization, two- or four-digit years: month first (`6/11/1966`, `06-11-66`, `06.11.1966`, `6 11 1966`), day first (`11/06/1966`), year first (`1966-06-11`), no separators (`06111966`, `19660611`), month name first (`June 11, 1966`, `Jun. 11th, '66`, `Sept. 5, 1960`), and day then name (`11 June 1966`, `11th of June, 1966`). It matches only that client's date, so other dates are left alone.
    - New test `redact_birth_dates_cases` (no AI): 20 forms redacted, and 8 that must not be (other dates in 1966 and 2026, a month and year alone, amounts, a longer number). All pass on Snowflake, run read-only.
    - A read-only preview over the stored rows: it changes that one note and no call.
  - **A test bug, found with it:** the test joined a note's subject to its body, and most notes have no subject, so the notes check skipped them; the passages check caught the leak instead. It now treats a missing subject as empty.
  - `CLIENT_PASSAGES` needs one full refresh to take the corrected note. No AI calls.
- **Done when** the full run passes its tests.
- **`IPS_TERMS` written early, 2026-12-10,** because gold reads it and wouldn't parse without it.
  - One `AI_EXTRACT` call per PDF from the documents stage's directory table. `ai_sample: true` limits it to the Whitfield statement.
  - The household, effective date and version come from the file name. The model's reading of the household and date is kept and checked against it.
  - The model is asked for each percentage "exactly as written", and `clean_percent` standardizes it, so the planted forms are read by a rule, not by the model. If the sample shows the model normalizing them anyway (returning `50` for `fifty percent`), `clean_percent` gives NULL for a bare `50` and the `not_null` tests fail, which is the signal to change the prompt.
  - Test `ips_terms_read_correctly`: the allocation totals 100, the extracted household and date match the file name, and the Whitfield limit is 10.

### 9. Gold base tables and the view macro

**Done 2026-12-10, with steps 7, 10 and 11 in one build:** 25 models and 54 tests pass, with the one expected warning from step 7. `test_step3.sql` then passed all 42 checks: no business role reads silver or a `_BASE` table, the three client-facing roles read the gold views, only the AML officer reads AML, and the owners are right. Still to do: the signed-in checklist below.

- **Builds:**
  - `macros/gold_view.sql`:
    - **`gold_view(base_model)`** writes a secure view from the base model's YAML. Each column marked `config.meta.pii` becomes `GOVERNANCE.POLICIES.MASK_<pii>(column, household_id)`, and a base with `household_id` gets `WHERE household_id IN (SELECT household_id FROM GOVERNANCE.ACCESS.MY_HOUSEHOLDS)`.
    - **It fails the compile** if the base lists no columns, if it has no `household_id` and isn't marked `public`, or if a column's `pii` value has no view function or sits in a table without a household.
    - **`gold_base_models()`** lists every gold table, for the tests.
  - Each README view is a pair:
    - `gold_<entity>_base`, aliased `<ENTITY>_BASE`;
    - `gold_<entity>`, aliased `<ENTITY>`, a one-line secure view: `{{ gold_view('gold_<entity>_base') }}`.
  - **`HOUSEHOLDS`:**
    - Advisor and branch names.
    - Risk profile, concentration limit and its source, the statement it came from, and AUM at the latest business date.
    - **Risk profile, a design gap filled:** the CRM records it on each client, not the household. The household's is its active clients' profile, which is the same for every household in the generator (checked offline). If clients ever disagreed, the most conservative one is used, and a test flags it.
    - **Limit:** the latest statement in effect at the latest business date, otherwise `concentration_limit_default_pct` (10, a project variable).
  - **`CLIENTS`:** the README's fields. Date of birth and tax ID are masked.
  - **`ACCOUNTS`:** account number masked; type, model portfolio and status; opened and closed dates.
  - **`HOLDINGS_DAILY`:**
    - Incremental like `POSITIONS_DAILY`: each newly loaded date is replaced whole.
    - Valued at `PRICES_DAILY`'s close, with cash at 1.00.
    - Carries the security type, asset class and sector, for allocation and sector questions.
    - **`weight_in_household_pct`** is in percent, like the limits. Summing it over a household's accounts gives the household's weight in a security, which is what the limit applies to.
  - **`TRANSACTIONS`:** incremental, merging on `transaction_id`.
  - **`SECURITIES`, `PRICES_DAILY`:** through the same macro, marked `public`, so their views have no filter.
- **Tests:**
  - **`gold_tables_have_household_id`:** reads the built tables' columns, so a table the YAML gets wrong still fails. It fails at compile time if a gold table isn't in `gold_base_models()`.
  - **`gold_views_match_bases`:** each view has its base's columns in the same order, and each marked column is wrapped in its function, checked in the view's stored definition.
  - **`households_clients_share_risk_profile`.**
  - `unique` keys, `not_null` household IDs, and a close for every held security.
  - `test_step3.sql` (step 6's script, extended) checks that business roles see the views but no `_BASE` table.
- **Then, signed in as each demo user by hand,** once each has a password and MFA (they were created without one), a checklist: Advisor A and B see only their own households, with tax IDs showing the last four digits; the branch manager sees both, with tax IDs, account numbers and dates of birth masked; compliance sees every household unmasked; the AML officer sees no gold view.
- **Done when** the build and the test pass.

### 10. Gold calculations

**Done 2026-12-10, with step 9.**

- **`performance_returns_link` rewritten after the build.** Its first check, on households with no deposits or withdrawals, ran on nothing: all 110 have a flow. It now checks that every period return compounds from the day before, (1 + today's) = (1 + yesterday's) x (1 + the day's return), within the month, quarter, year and since the start, and starts afresh on each period's first day: 55,000 checks, no breaks, run read-only. Run with weeks in place of months, it reports 2,970 breaks, so it does catch a wrong boundary.

- **Builds:**
  - **`PERFORMANCE_DAILY`:**
    - Each household's value, net flows (deposits minus withdrawals), and daily return.
    - Period returns for the month, quarter and year to date, and since the start, linked with `EXP(SUM(LN(1 + r))) - 1`.
    - Returns are fractions; weights and limits elsewhere are percents.
    - Incremental, but a later day's period returns depend on every earlier day, so each run recomputes from the earliest date whose holdings or transactions changed.
  - **`ALLOCATION`:**
    - Each household's actual weight in each asset class (US equity, international equity, bonds, cash) on the latest business date.
    - Against its statement's target, otherwise its model portfolio's, with `target_source` saying which. Drift is in percentage points.
    - **A sixth seed, `model_portfolios.csv`:** each risk profile's target by asset class. The targets existed only in the generator's `portfolios.py`, so the seed is written from it, with a pytest (`test_model_portfolios.py`) keeping the two equal. The README says five seeds; step 13 updates it.
  - **`FEES`:**
    - One row per household and quarter: AUM at the previous close, computed tier, the CRM's tier, fee due and fee charged.
    - It mirrors the ledger's rule, including one edge: an account that closes on the fee day, or was emptied the day before, doesn't count toward the assets. None does in the history (checked offline: the 2026-06-29 closure is fully closed by 2026-07-01), but the daily runs could hit it.
    - A full outer join keeps a charge with no fee due, and a fee due with no charge.
- **Tests:**
  - **`fees_charged_match_fees_due`:** to the cent, for the quarters starting 2026-04-01 and 2026-07-01.
  - **`performance_returns_link`:** a household with no deposits or withdrawals has a since-start return equal to its change in value since its first day, and on a month's first day the month-to-date return equals that day's return. If no household goes the whole history without a flow, the first half checks nothing; I'll report that at the build.
  - **`concentrated_households_over_limit`:** the six planted households (HH-00009, 00030, 00045, 00080, 00085, 00095, from the generator) each have a stock over their limit on 2026-03-09, summed over their accounts. The Whitfields' limit comes from their statement.
  - **`allocation_adds_up`:** actual and target weights each total 100 per household.
- **Done when** the build passes.

### 11. AML views

**Done 2026-12-10,** with step 9's build.

- **Builds:**
  - Silver: `AML_FLAGS`, each flag's latest version, and `AML_FLAG_TRANSACTIONS`, each flag and transaction pair's latest. Both carry `AML_ONLY` (step 6), so only the AML officer and the transform service see rows.
  - The `AML` schema's secure views: `FLAGS` (with the household's name, advisor and branch), `FLAG_TRANSACTIONS` (with each transaction's details) and `KYC` (each client's identity and KYC status). The schema's future grants give them to `AML_OFFICER` only.
- **Tests:**
  - `aml_flagged_transactions_in_flagged_account`: each flagged transaction exists, is in the flag's account, and falls within the flag's window.
  - Keys, and links from flags to accounts and from links to flags.
  - `test_step3.sql`: only the AML officer reads the three views.
- **Done when** the build and `test_step3.sql` pass.

### 12. The catch-up build

**Written 2026-12-10; not run on the account.** Changed from the design plan's Decision 4, by your direction: no schedule. The project is brought up to date by hand, before a day of using or demoing it.

- **Builds:**
  - `catch_up` loads every pending date, as before, then runs `dbt_runner.build_warehouse`: `dbt build --exclude resource_type:seed --vars "{through_date: ...}"`. Silver with its AI enrichment, gold and AML, with every test. It builds even when no date was pending, so a model change takes effect. Each model takes only what's new, so the AI models redact only the new days' notes and calls, about nine notes and two calls a day.
  - `daily_batch` builds too, after a date that closed. `first_run` calls `catch_up` with `build=False`, because on a new account the build waits for step 3.
  - `serve.py` no longer schedules `catch_up`; every deployment runs by hand.
  - New command: `uv run wealth catch-up` (`--through`, `--no-build`), with the Prefect server running.
- **Tests:** `tests/test_catch_up.py`: catch-up loads each pending date and then builds once; builds with nothing pending; stops at a day not closed and still builds; `--no-build` only loads; `daily_batch` builds only a closed date; no served deployment has a schedule; the command parses. `test_dbt_runner.py` checks the build command. 286 pytest pass.
- **If `wealth serve` is running,** restart it, and check in the Prefect UI that `catch_up` shows no schedule.
- **Then, with your OK:** one `uv run wealth catch-up`.

### 13. README and spec updates

The design plan's "Docs to update", one README section at a time for your review, and Getting started's step 3.

Found while building, beyond that list:
- Governance, Audit: `AUDIT.UNMAPPED_HOUSEHOLDS` became `AUDIT.MAPPED_HOUSEHOLDS`, a view over the mappings, with the dbt test doing the comparison (step 6).
- Six seeds, not five (step 10); CRM history as a table rebuilt each run (step 5); the new gold columns.
- Silver, AI enrichment (step 8): `IPS_EXTRACTIONS` stores the raw answers and `IPS_TERMS` is a view over them; the pattern pass labels tax IDs `[NATIONAL_ID]`, as `AI_REDACT` does; the dates-of-birth post-hook; subjects keep surnames, by decision.
- Silver, filings (step 7): items over a million characters are flagged, and search reads at most 1.5 million of each.
- Getting started: `catch_up` is no longer scheduled; `uv run wealth catch-up` before each day of use (step 12). Step 3's commands, and setting each demo user's password and MFA before the signed-in checks.

## Build order

Each command runs from `dbt/` on its own target folder, with your OK. Steps 4 to 7 build together, then the SECURITYADMIN script, then AI, then gold and AML.

1. `snowflake/run_step3.sh`: makes `MAPPED_HOUSEHOLDS` and runs `test_step3.sql`, whose silver, gold and AML checks SKIP for now.
2. `dbt seed`.
3. `dbt build --select path:models/staging path:models/silver path:tests/cleaning path:tests/silver --exclude tag:ai`: steps 3 to 7, and step 11's silver tables. The governance post-hooks run on each model.
4. `dbt test --select path:tests/governance`. It's a separate command because dbt gives `governance_applied` the `ai` tag of the AI models it depends on, so step 3's `--exclude` would drop it. Then `snowflake/run_step3.sh --test-only`, whose silver checks now run.
5. The AI sample: `dbt build --select tag:ai --vars '{ai_sample: true}'`. Spends credits.
6. The AI full run: `dbt build --select tag:ai`. Spends credits.
7. `dbt build --select path:models/gold path:tests/gold path:models/aml`, then `snowflake/run_step3.sh --test-only`, then the signed-in checklist (step 9).
