# Step 2 build plan

This is the order in which step 2 gets built: the market data import, the landing stage and bronze, and the Python generators. The design behind each piece, and why, is in [plan-step2-data-sources.md](plan-step2-data-sources.md). This file says only what gets built, how it's tested, and when it touches something outside this machine.

## How we work through it

- **One step at a time.** I build a step, run its tests, and stop. I report what I built, the test results, and anything that changed the design plan. The next step starts when you approve it.
- **Nothing runs against the `wealth_admin` account, or calls Yahoo, without your OK.** Each step says what it would run. The SQL converges on rerun, because step 1 is already in the account.
- **Every step is tested.** The SQL steps add checks to the throwaway test `snowflake/tests/test_step2.sql`, which cleans up after itself. The Python steps add pytest tests that need no network.
- **Nothing generated or fetched is committed.** `pipeline/out/` and dbt's build folders are in `.gitignore`.

## Done before this plan

- **The repo layout:** `snowflake/` (`platform/`, `bronze/`, `tests/`), `pipeline/` and `dbt/`. Step 1 moved into it, and the paths inside its scripts and the README were updated. The account itself is unchanged.
- **The holiday file,** `dbt/seeds/market_holidays.csv`: the NYSE's 2026–2028 closures and early closes. It's checked, and the spec's history window, 2026-06-08 to 2026-12-04, is exactly 126 trading days by it.
- **`.gitignore`** covers `pipeline/out/` and dbt's build folders.

## Only you can do these

| What | Needed by |
|---|---|
| Get "Snowflake Curated Data (Free)" in Snowsight, signed in with the ACCOUNTADMIN role (design plan, Part A) | Step 3 |
| Copy `pipeline/.env.example` to `pipeline/.env` and fill in your account identifier | Step 5 |

## The steps

| # | Step | Runs where | Your OK needed for |
|---|---|---|---|
| 1 | Python project and trading calendar (done) | This machine | Nothing |
| 2 | Market data fetcher | This machine, with yfinance stubbed | Nothing |
| 3 | Probes and the company universe | Account, Yahoo | The Marketplace probe, and about 104 requests to Yahoo |
| 4 | Bronze tables and the loading test | Account | Running `run_step2.sh` |
| 5 | Loading files, and the price history | Account, Yahoo | The first real data load |
| 6 | dbt project and `PRICES_DAILY` | Account | `dbt seed` and `dbt build` |
| 7 | The world: firm, clients and accounts | This machine | Nothing |
| 8 | The ledger replay | This machine, then one read-only query | The read-only query |
| 9 | Custodian files and planted problems | This machine | Nothing |
| 10 | CRM changes, suspicious activity and flags | This machine | Nothing |
| 11 | Prefect flows and the backfill | Account, Yahoo | Three test dates, then the backfill |
| 12 | Access mappings | Account, as SECURITYADMIN | Loading the mappings |
| 13 | Investment policy statements | Account | Uploading the PDFs |
| 14 | Notes and emails | Account, with AI | Each point where credits are spent |
| 15 | README and spec updates | This machine | Nothing |

### 1. Python project and trading calendar

**Done 2026-12-09.** 59 tests pass. Python is pinned to 3.13, because dbt and the Snowflake connector lag new Python releases. The calendar module is `trading_calendar.py`, not `calendar.py`, so it can't shadow the standard library's `calendar` module, which pandas and yfinance import.

- **Builds:**
  - `pipeline/pyproject.toml`, a uv project with versions pinned in `uv.lock`. Packages are added in the step that first needs them.
  - `.env.example`.
  - `config.py`: settings read from `.env`. A blank value counts as not set, and a blank path is rejected.
  - `trading_calendar.py`: whether a date is a trading day, when its session closes, the trading days between two dates, and the nth trading day before or after a date. A date in a year the holiday file doesn't cover raises an error.
- **Tests:**
  - **The holiday file:** every row is a weekday, no date repeats, each year has at least nine closures, and every early close has a time.
  - **The calendar:** weekends, holidays and early closes, and an uncovered year raises an error.
  - **The window:** 2026-06-08 to 2026-12-04 is 126 trading days.
- **Done when** `uv run pytest` passes.

### 2. Market data fetcher

- **Builds:** `market.py`, as in design plan Part G:
  - Which dates are fetched: trading days only, only after the close plus two hours, and each date only once.
  - One download per date, with `auto_adjust=False`.
  - Only complete responses land.
  - The prices file and the ten-day actions file, written byte-identically, plus their manifest rows.
  - Until step 3, it reads the universe from a test file.
- **Tests:** the fetcher tests in design plan Part E, with yfinance replaced by a stub that returns made-up prices.
- **Done when** pytest passes.

### 3. Probes and the company universe

1. **The Marketplace gate.**
   - **Builds:** `snowflake/platform/08_marketplace.sql`, which grants the shared database to the transform service, and the probe queries in design plan Part A.
   - **Records** how far behind the prices and the filings are, and whether 10-K text has its Item 1A and Item 7 sections. If the prices turn out to be current, we stop and revisit Decision 1.
2. **The universe.**
   - **Builds:** `dbt/seeds/universe.csv`: the S&P 100 as published in December 2026, from a maintained public list checked against S&P, plus the four ETFs. CIKs come from the Marketplace's company index.
3. **The yfinance probe.**
   - **Builds:** `pipeline/probe_market.py`, which makes one download for the 104 tickers over the window and records the results in the design plan.
   - **Checks:** ETFs, `BRK-B`, what Close means, dividends and splits.
   - **Drops** any ticker that split or has missing closes.
- **Done when** `universe.csv` has a close for every ticker on every trading day in the window, no ticker split, and the findings are recorded.

### 4. Bronze tables and the loading test

- **Builds:**
  - `snowflake/bronze/custodian.sql`, `crm.sql`, `compliance.sql`, `yahoo.sql` and `load_audit.sql`, as in design plan Part B: text columns, the four file columns, PII tags, and `AML_ONLY` on both flags tables.
  - `snowflake/run_step2.sh`.
- **First, check** which role can set the PII tag and `AML_ONLY` on a table that SYSADMIN owns. Step 1's test tags columns as the transform service, so bronze may need a short SECURITYADMIN script for its tags and policies.
- **Tests,** in `test_step2.sql`: the object and loading checks in design plan Part E.
  - Columns land by header name, a bad date loads as text, and a short row loads with empty values.
  - A corrupt gzip file and a malformed JSON file are each skipped whole.
  - A header-only file loads 0 rows, and a rerun loads nothing.
  - The ingest service can insert but not read, and the transform service can read.
- **Done when** the test passes, and rerunning the scripts changes nothing.

### 5. Loading files, and the price history

- **Builds:**
  - `snowflake_io.py`: key-pair connections for the ingest and transform services, `PUT` without overwrite, `COPY` with an explicit file list, reading `COPY`'s results, and writing `LOAD_AUDIT`.
  - A command that fetches and loads the market data for a date range. Prefect wraps it in step 11.
- **Tests:** pytest checks that `COPY` results become `LOADED`, `REJECTED` or `TRUNCATED` correctly.
- **Then, with your OK,** the first real data: one download for the window, 252 files uploaded as the ingest service, then `COPY` and audit.
- **Done when:**
  - Every file has a `LOADED` audit row.
  - `YAHOO_PRICES` has 104 rows for each of the 126 dates.
  - A rerun loads nothing.

### 6. dbt project and `PRICES_DAILY`

- **Builds:**
  - `dbt_project.yml`, and a profile using the transform service's key.
  - `macros/generate_schema_name.sql`.
  - The `universe` and `market_holidays` seeds.
  - `models/staging/yahoo/`: the sources file, `stg_yahoo__prices` and `stg_yahoo__actions`.
  - `models/silver/prices_daily.sql`.
- **Tests:**
  - 104 closes on every trading day, and none on any other date.
  - No close moves more than 40% in a day.
  - Every close is within 0.0001 of a whole cent.
  - Each file's dates match its name.
  - No universe ticker splits.
- **Done when** `dbt build` passes and `PRICES_DAILY` holds 126 × 104 closes.

### 7. The world: firm, clients and accounts

- **Builds:**
  - `rng.py`: seeds from a hash.
  - `world/`: branches, advisors, associates, households, clients, accounts, model portfolios and starting holdings, from `WORLD_SEED`.
  - The `fee_schedule` and `label_maps` seeds.
  - The writer for the mapping files.
- **Tests:**
  - The same seed gives the same world.
  - Every fake value is in its safe range.
  - The counts match the spec's targets.
  - Every demo user has a mapping.
- **Done when** pytest passes.

### 8. The ledger replay

- **Builds:** `sim/ledger.py`, which replays every business date from the starting holdings:
  - Deposits, rebalancing, withdrawals and quarterly fees.
  - Interest on cash.
  - Real dividends, paid on the tenth trading day.
  - Concentrated positions that are never rebalanced.
- **Tests:** with fixture prices,
  - Each day's positions equal the day before plus that day's transactions.
  - Cash never goes below zero.
  - A replay to day D equals a replay to D−1 plus one more day.
  - Dividend entitlement follows the ex-dividend date.
- **Then, with your OK,** one read-only query as the transform service, to replay the real 126 days and check the totals.

### 9. Custodian files and planted problems

- **Builds:**
  - `planted.py`, with every planted problem from the spec.
  - `writers/custodian.py`, for accounts, positions and transactions.
  - The day's manifest.
- **Tests:**
  - A rerun gives byte-identical files.
  - The planted counts match `planted.py`.
  - The manifests match the rows written.
  - The restated v2 positions file arrives with the next day's files (Decision 2).

### 10. CRM changes, suspicious activity and flags

- **Builds:** `sim/crm_changes.py`, `sim/patterns.py` (the patterns and their decoys), and `writers/crm.py` and `writers/flags.py`.
- **Tests:**
  - Each pattern meets its definition, and no decoy does.
  - Every flag links only to transactions in the flagged account.
  - A flags file exists every business day, even when it's empty.

### 11. Prefect flows and the backfill

- **Builds:**
  - The `daily_batch`, `catch_up` and `first_run` flows.
  - `serve.py`, and the concurrency limit of one batch run at a time.
  - The task rules: no results kept by Prefect, and no record contents in logs.
- **With your OK:**
  1. Three dates end to end.
  2. The backfill from 2026-06-08.
  3. `catch_up` from 2026-12-07 to yesterday.
- **Done when** the after-backfill checks in `test_step2.sql` pass.

### 12. Access mappings

- **Builds:** `snowflake/platform/09_mappings.sql`, and a mappings mode in `run_step2.sh` that uploads the files and loads them as SECURITYADMIN.
- **Tests:** every demo user has a mapping row, and each table's count matches the spec.

### 13. Investment policy statements

- **Builds:** `writers/ips_pdf.py`: 25 PDFs with fixed metadata, so a rerun gives the same files. Two households get a newer version.
- **With your OK,** uploads them to `LANDING.DOCS_STAGE`.

### 14. Notes and emails

- **Builds:** `writers/notes.py`. It calls `AI_COMPLETE` as the transform service and inserts the planted PII after the model writes each note (Decision 6).
- **With your OK at each point:**
  1. Three sample notes per candidate model, to choose one.
  2. The first 20 notes, to estimate the cost.
  3. The rest.

### 15. README and spec updates

The list in the design plan's "Docs to update" section, plus step 2 in the README's Getting started.
