# Step 2 build plan

This is the order in which step 2 gets built: the market data import, the landing stage and bronze, and the Python generators. The design behind each piece, and why, is in [plan-step2-data-sources.md](plan-step2-data-sources.md). This file says only what gets built, how it's tested, and when it touches something outside this machine.

## How we work through it

- **One step at a time.** I build a step, run its tests, and stop. I report what I built, the test results, and anything that changed the design plan. The next step starts when you approve it.
- **Nothing runs against the `wealth_admin` account, or calls Yahoo, without your OK.** Each step says what it would run. The SQL converges on rerun, because step 1 is already in the account.
- **Every step is tested.** The SQL steps add checks to the throwaway test `snowflake/tests/test_step2.sql`, which cleans up after itself. The Python steps add pytest tests that need no network.
- **Nothing generated or fetched is committed.** `pipeline/out/` and dbt's build folders are in `.gitignore`.

## Done before this plan

- **The repo layout:** `snowflake/` (`platform/`, `bronze/`, `tests/`), `pipeline/` and `dbt/`. Step 1 moved into it, and the paths inside its scripts and the README were updated. The account itself is unchanged.
- **The holiday file,** `dbt/seeds/market_holidays.csv`: the NYSE's 2026–2028 closures and early closes. It's checked, and the history window is exactly 126 trading days by it: first 2026-06-08 to 2026-12-04, and since Decision 1's revision 2026-03-09 to 2026-09-04.
- **`.gitignore`** covers `pipeline/out/` and dbt's build folders.

## Only you can do these

| What | Needed by |
|---|---|
| ~~Get "Snowflake Curated Data (Free)" in Snowsight, signed in with the ACCOUNTADMIN role (design plan, Part A)~~ Done 2026-12-09, as `SNOWFLAKE_CURATED_DATA_FREE` | Step 3 |
| Copy `pipeline/.env.example` to `pipeline/.env` and fill in your account identifier, and `MARKETPLACE_DB=SNOWFLAKE_CURATED_DATA_FREE` | Step 5 |

## The steps

| # | Step | Runs where | Your OK needed for |
|---|---|---|---|
| 1 | Python project and trading calendar (done) | This machine | Nothing |
| 2 | Market data fetcher (done) | This machine, with yfinance stubbed | Nothing |
| 3 | Probes and the company universe (done) | Account, Yahoo, the web | The Marketplace probe and a small Yahoo probe (both done 2026-12-09), then looking up the S&P 100 list |
| 4 | Bronze tables and the loading test (done) | Account | Running `run_step2.sh` |
| 5 | Loading files, and the price history (built; runs pending) | Account, Yahoo | The six-month download (about 101 requests) and the first real load |
| 6 | dbt project and `PRICES_DAILY` (built; runs pending) | Account | `dbt seed` and `dbt build` |
| 7 | The world: firm, clients and accounts (done) | This machine | Nothing |
| 8 | The ledger replay (built; runs pending) | This machine, then one read-only query | The read-only query |
| 9 | Custodian files and planted problems (done) | This machine | Nothing |
| 10 | CRM changes, suspicious activity and flags (done) | This machine | Nothing |
| 11 | Prefect flows and the backfill (built; runs pending) | Account, Yahoo | Three test dates, then the backfill |
| 12 | Access mappings (built; runs pending) | Account, as SECURITYADMIN | Loading the mappings |
| 13 | Investment policy statements (built; runs pending) | Account | Uploading the PDFs |
| 14 | Notes, emails and call transcripts (built; runs pending) | Account, with AI | Each point where credits are spent |
| 15 | README and spec updates (drafted; for your review) | This machine | Nothing |
| 16 | Replacing 14 companies in the universe (done) | Account | The read-only `probe_universe.sql` |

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
  - **The window:** 2026-06-08 to 2026-12-04 is 126 trading days. (Moved to 2026-03-09 to 2026-09-04 on 2026-12-09, when the demo moved behind the real calendar; the tests moved with it.)
- **Done when** `uv run pytest` passes.

### 2. Market data fetcher

**Done 2026-12-09.** 99 tests pass, 40 of them new; nothing called Yahoo. What changed from the plan:

- **`delivery.py` is new.** It writes files the way every source will: the stage path, the gzipped CSV with a fixed header, atomic writes, and the manifest. The generators in steps 7 to 10 reuse it. A date's manifest is written after its files, so a date with no manifest counts as not written and is fetched again.
- **The fetcher takes a range of dates** as well as one date. The backfill is one call for the 126 days and one download, and dates already delivered inside the range are skipped.
- **Retries belong to the flow.** A missing close, an empty response or a rate limit raises `MarketDataNotReady`, which step 11's Prefect task retries 8 times, 30 minutes apart. An unexpected table shape raises `YahooShapeError`, which isn't retried.
- **yfinance doesn't raise on a failed ticker.** It logs the error and leaves that ticker's columns empty, including on a rate limit. So the completeness check is what catches a throttled download, not the `YFRateLimitError` handler.
- **A date with only one of its two files on the stage stops the fetch** with `DeliveryConflict`, since fetching it again could pair a new file with an old one.
- **Every download option is spelled out,** including `ignore_tz=True`, so a changed default in a later yfinance release changes nothing.
- **pandas is a direct dependency**, since the fetcher reads yfinance's table with it.
- **The stage lookup is a parameter.** Step 5 supplies it from `snowflake_io.py`. Until then only the local check runs.

- **Builds:** `market.py`, as in design plan Part G:
  - Which dates are fetched: trading days only, only after the close plus two hours, and each date only once.
  - One download per date, with `auto_adjust=False`.
  - Only complete responses land.
  - The prices file and the ten-day actions file, written byte-identically, plus their manifest rows.
  - Until step 3, it reads the universe from a test file.
- **Tests:** the fetcher tests in design plan Part E, with yfinance replaced by a stub that returns made-up prices.
- **Done when** pytest passes.

### 3. Probes and the company universe

**Done 2026-12-09.** 121 tests pass. The Marketplace probe and a small yfinance probe ran with your OK. Their findings are in the design plan: Part A, Results, and Part G, Small probe. You asked for a small Yahoo probe first, and for the intake to be built before six months of data come in, so the six-month download moved to step 5.

1. **The Marketplace gate.** Done.
   - **Built:** `snowflake/platform/08_marketplace.sql`, which grants the shared database to the transform service. It's written but not run; `run_step2.sh` runs it in step 4. And `snowflake/tests/probe_marketplace.sql`, the read-only probe.
   - **Found:** prices and filings both end at 2026-09-09, 91 days behind. You then decided the demo runs on the listing's date, with prices still from yfinance (design plan, Decision 1), and the history window moved back 13 weeks. The filing text comes split by item, usable as it is for 85 of the 99 companies; the other 14 are replaced (step 16).
2. **The small yfinance probe.** Done.
   - **Ran:** one download of four tickers over three weeks, and one with a made-up ticker, about six requests. Nothing was saved in the repo.
   - **Changed the fetcher:**
     - It records a fund's capital gains as `CAPITAL_GAIN` actions, since ETFs carry that column.
     - A day now counts as full only when every ticker has a close and a volume above zero.
     - The fetch writes the full days before the first incomplete one, then stops, and the next run picks up at that day.
   - **Ran the fetcher** on the saved table into a scratch folder: seven days written, and a rerun made no request.
3. **The universe.** Done.
   - **Built:** `dbt/seeds/universe.csv`: the S&P 100 as it stood on 2026-09-09, the demo's today when the universe was set (Decision 1), plus the four ETFs. It comes from Wikipedia's list as of that date, with every change since its table's stated date checked against S&P's announcements, and CIKs from the Marketplace's `COMPANY_INDEX`. Also `universe.py`, which reads and checks it, and a `UNIVERSE_FILE` setting.
   - **103 tickers, not 104:** HONA, a member on 2026-09-09, has no close before 2026-06-15, so it's left out under the rule for missing closes. The counts in both plans now say 103.
   - **Ran:** one more small Yahoo download, of HONA and BNY over the window, about two requests, and three read-only queries of the listing.
- **Done when** `universe.csv` lists each company once, with a CIK for every company and none for the ETFs, and the probe findings are recorded.

### 4. Bronze tables and the loading test

**Done 2026-12-09.** The second full run of `run_step2.sh` passed all 30 checks, with 6 skipped until the price history is loaded, and changed nothing on the account.

**First run:** 23 passed, 5 failed, 6 skipped. Two findings changed the plan, and the test now expects what Snowflake does:

- **A short row fails its whole file.** With the header parsed, Snowflake rejects a file whose row has fewer fields than the header ("header defined 8 columns while data contains 3 columns"), even with `ERROR_ON_COLUMN_COUNT_MISMATCH = FALSE`. The README said a short row would load with empty values; it now says the file is rejected. No planted problem is a short row, so nothing else changes.
- **A rerun reports `LOAD_SKIPPED` for each file,** "File was loaded before.", not "0 files processed". Design plan Part B, Load audit, now says how the flow handles it, including a run that stopped between COPY and the audit.
- **File names:** COPY reports `batch_stage/` and then the path; `_file_name` holds the path alone, the same as the manifest. Data rows count from 1.

- **Builds:**
  - `snowflake/bronze/custodian.sql`, `crm.sql`, `compliance.sql`, `yahoo.sql` and `load_audit.sql`, as in design plan Part B: text columns, the four file columns, PII tags, and `AML_ONLY` on both flags tables.
  - `snowflake/run_step2.sh`. It runs `08_marketplace.sql` as ACCOUNTADMIN, then the bronze scripts, then the test.
  - `snowflake/tests/make_step2_files.sh`, which writes the test's small files to a temporary folder. The test uploads them with `PUT`, the way the pipeline delivers its files. They're made outside SQL because SQL can't write a broken gzip file.
- **Checked first:** SYSADMIN can set both itself. Step 1 (`05_governance.sql`) granted it APPLY on the PII tag and on `AML_ONLY`, and it owns the bronze tables, so no SECURITYADMIN script is needed. Each tag is set with `ALTER ... SET TAG` after its `CREATE`, and `AML_ONLY` is added by a block that checks first, so a rerun puts back anything removed.
- **Tests,** in `test_step2.sql`: the object and loading checks in design plan Part E.
  - Columns land by header name, a bad date loads as text, and a short row gets its whole file skipped.
  - A corrupt gzip file and a malformed JSON file are each skipped whole.
  - A header-only file loads 0 rows, and a rerun loads nothing.
  - The ingest service can insert but not read, and the transform service can read.
  - Also: the Marketplace read (transform yes; ingest and advisor no), each table's columns and types, the tags on exactly the expected eight columns, and `AML_ONLY` on both flags tables.
  - How COPY and `METADATA$FILENAME` name a file, which step 5's audit relies on.
  - The after-the-backfill checks that need only bronze print `SKIP` until step 5. The rest of Part E's list comes with the steps that build what they read: `PRICES_DAILY` (step 6), row counts (step 11) and mappings (step 12).
- **Done when** the test passes, and rerunning the scripts changes nothing.

### 5. Loading files, and the price history

**Built 2026-12-10; the runs are pending.** `snowflake_io.py` (30 tests), `market_load.py`, and `check_market.py` (4 tests), with the commands `wealth fetch-market`, `wealth check-market` and `wealth load-market`. Nothing has called Yahoo or the account yet.

- **Changed:** step 4's test now also loads an empty gzip JSON file. Every CRM entity gets a file every day, empty when nothing changed, and the loader raises an error for any file COPY reports nothing for. If Snowflake reports an empty file as anything but `LOADED` with 0 rows, the CRM writer has to change before the backfill.

- **Builds:**
  - `snowflake_io.py`: key-pair connections for the ingest and transform services, `PUT` without overwrite, `COPY` with an explicit file list, reading `COPY`'s results, and writing `LOAD_AUDIT`.
  - A command that fetches and loads the market data for a date range. Prefect wraps it in step 11.
- **Tests:** pytest checks that `COPY` results become `LOADED`, `REJECTED` or `TRUNCATED` correctly.
- **Then, with your OK,** the first real data, in three parts:
  1. **The six-month download**, about 101 requests: the fetcher writes the 126 dates, 2026-03-09 to 2026-09-04, to `pipeline/out/`. If a ticker comes back empty on some day, the fetch stops there and the rerun picks up from that day.
  2. **A check script reads those files before anything is uploaded:** the ETFs and `BRK-B` have closes, no universe ticker split, the dividends of three payers match what the companies announced, and no ticker has closes off a whole cent on two or more days. A ticker that split, or never has a close, is dropped from `universe.csv`, and the local files are deleted and fetched again, which is safe because nothing is on the stage yet.
     - **First run, 2026-12-10:** splits for BKNG (25-for-1), FDX and SPGI (spin-offs that Yahoo records as fractional splits), and SNDK's closes off a whole cent on most days, from an 8-for-1 split after the window. BKNG and FDX are dropped with no replacement; SPGI and SNDK are replaced by MPC and SYK (step 16). PLTR's one half-cent close is noted, not failed. Fetched and checked again the same day: every check passes.
  3. **The load:** 252 files uploaded as the ingest service, then `COPY` and audit.
- **Done when:**
  - Every file has a `LOADED` audit row.
  - `YAHOO_PRICES` has 101 rows for each of the 126 dates.
  - A rerun loads nothing.

### 6. dbt project and `PRICES_DAILY`

**Built 2026-12-10; `dbt seed` and `dbt build` are pending.** Also built: the `fee_schedule`, `label_maps` and `ticker_aliases` seeds; the Marketplace staging views; `SILVER.DEMO_TODAY`, the one definition of the demo's today (Decision 1); and `dbt_runner.py`, which runs dbt as the transform service. `PRICES_DAILY` is insert-only: full refresh is off, and it records a date only when all 103 closes are there. `test_step2.sql` repeats its checks and checks `DEMO_TODAY`, and they print `SKIP` until dbt has built them.

- **Builds:**
  - `dbt_project.yml`, and a profile using the transform service's key.
  - `macros/generate_schema_name.sql`.
  - The `universe` and `market_holidays` seeds.
  - `models/staging/yahoo/`: the sources file, `stg_yahoo__prices` and `stg_yahoo__actions`.
  - `models/silver/prices_daily.sql`.
- **Tests:**
  - 101 closes on every trading day, and none on any other date.
  - No close moves more than 40% in a day.
  - No ticker has closes off a whole cent on two or more days, which is how a history divided by a later split shows. One such day, such as PLTR's half-cent close on 2026-05-21, is rounded to the cent in staging (decided 2026-12-10).
  - Each file's dates match its name.
  - No universe ticker splits.
- **Done when** `dbt build` passes and `PRICES_DAILY` holds 126 × 101 closes.

### 7. The world: firm, clients and accounts

**Done 2026-12-10.** 18 tests pass. The world has 110 households, 197 clients and 371 accounts: 366 open on the first day, 5 open later and 3 close. What changed from the plan:

- **Concentration is measured per household,** as the README's "above their household's concentration limit" says. So a concentrated stock is sized at 16–26% of the household's assets. For the Whitfield household that made the Roth IRA 40% Apple, and the household $1.2 million, in tier 2.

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

**Built 2026-12-10; the read-only replay check is pending.** 18 tests pass. A replay of the 126 days on made-up prices takes about a second. What changed from the plan:

- **The smallest trade is $500, or 0.1% of the account,** not $1,000 or 0.5%. With the higher floors there were about 2,900 buys and sells, well short of the spec's 5,000; now there are about 4,700.
- **A new account invests on the day it opens.** Before, its first deposit sat in cash.
- **Cash earns 1% a year,** accrued daily and paid at month end.
- **Transactions run above the spec's first estimate of 17,000.** On made-up prices, with five dividends, the replay writes about 10,500. Counting each holding's real dividends, about 11,000 in the window because every account holds the four ETFs and AGG pays monthly, the estimate is about 20,000. You chose to take the real number: `wealth replay-check` on the loaded closes gave 18,881 (2026-12-10: BUY 3,142, DEPOSIT 1,033, DIVIDEND 10,627, FEE 736, INTEREST 2,208, SELL 553, WITHDRAWAL 582), and the spec and `test_step2.sql` now use it.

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

**Done 2026-12-10.** `test_generate.py` has 20 tests for steps 9 and 10. The restated positions file is version 2 of 2026-08-21 and arrives with 2026-08-24's files. Money is written as text from 2026-06-02.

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

**Done 2026-12-10.** Four structuring patterns and three rapid-movement patterns make 7 flags, and two large wires are decoys. Every flag stays `OPEN`. Each CRM entity gets a file every day, empty when nothing changed (see step 5).

- **Builds:** `sim/crm_changes.py`, `sim/patterns.py` (the patterns and their decoys), and `writers/crm.py` and `writers/flags.py`.
- **Tests:**
  - Each pattern meets its definition, and no decoy does.
  - Every flag links only to transactions in the flagged account.
  - A flags file exists every business day, even when it's empty.

### 11. Prefect flows and the backfill

**Built 2026-12-10; the runs are pending.** `batch.py`, `flows/daily.py`, `flows/documents.py` and `serve.py`, with 12 tests. What changed from the plan:

- **Notes have their own manifest,** written apart from the day's other files, so the backfill can run before any note exists and `catch_up` judges a date complete without them.
- **`first_run` records every history close in one dbt build,** and each later date's `record_closes` skips dbt when its date is already recorded.
- **The batch lock is strict:** a flow fails if the `wealth-batch` limit doesn't exist. `serve.py` creates it.
- **Commands that write to Snowflake take the lock too** (decided 2026-12-10): `load-market`, `run-dates`, `notes` and `calls`, through `batch_lock.py`. Without it, a command and a served flow could each load the same file and write two LOADED audit rows, or append a date's closes twice. So they need the Prefect server running, and they stop with exit code 3, saying why, if it isn't or if a flow holds the slot for more than ten seconds.
- **The first run takes the bulk download, then rolls forward one day at a time** (confirmed 2026-12-10). `first_run` fetches and loads the whole history; from then on `catch_up` runs each date after the last complete one, oldest first. If the listing jumps ahead by more than a day, `catch_up` still runs the missed dates in order.

- **Builds:**
  - The `daily_batch`, `catch_up` and `first_run` flows.
  - `serve.py`, and the concurrency limit of one batch run at a time.
  - The task rules: no results kept by Prefect, and no record contents in logs.
  - `fetch_market` calls the fetcher from the first history date through the business date, and retries `MarketDataNotReady` 8 times, 30 minutes apart. Delivered days cost no request, so a retry picks up at the first day not yet delivered.
- **With your OK:**
  1. Three dates end to end.
  2. The backfill from 2026-03-09.
  3. `catch_up` from 2026-09-08 to the demo's today, the listing's latest date (Decision 1).
- **Done when** the after-backfill checks in `test_step2.sql` pass.

### 12. Access mappings

**Built 2026-12-10; the load is pending.** `09_mappings.sql` replaces the four tables in one transaction, and only after checking that all four files are on the stage with rows, so a missing file can't empty a table. `run_step2.sh --mappings` uploads `pipeline/out/mappings/` as SECURITYADMIN, runs it, then runs the test. The counts are 5, 135, 8 and 7 rows.

- **Builds:** `snowflake/platform/09_mappings.sql`, and a mappings mode in `run_step2.sh` that uploads the files and loads them as SECURITYADMIN.
- **Tests:** every demo user has a mapping row, and each table's count matches the spec.

### 13. Investment policy statements

**Built 2026-12-10; the upload is pending.** 6 tests pass. 27 PDFs: 25 households, and newer statements for two of them, with a different position limit. A rerun gives byte-identical files. The Whitfield statement writes its limits in four forms (50%, 0.15, thirty percent and 5%), for step 3's extraction to handle. `wealth ips --upload` and the `ips_documents` flow put them on `LANDING.DOCS_STAGE/ips/`.

- **Builds:** `writers/ips_pdf.py`: 25 PDFs with fixed metadata, so a rerun gives the same files. Two households get a newer version.
- **With your OK,** uploads them to `LANDING.DOCS_STAGE`.

### 14. Notes and emails

**Built 2026-12-10; every AI run is pending.** 10 tests pass, with the model call stubbed. Each note's prompt asks for a `{{PII}}` placeholder where the planted value goes, and the writer puts the value in afterwards, so the model never sees it (Decision 6). `AI_COMPLETE` returns JSON matching a schema, on `AI_WH`. Commands: `wealth notes --max-notes 20`, then the rest.

- **Model:** you chose `claude-sonnet-4-5` on 2026-12-10, without the sample comparison. It's documented for the AWS US cross-region group. About 1,085 notes over the history, with prompts of about 540 characters, come to roughly 3 to 4 credits. `wealth notes-sample` stays, for comparing models later.
- **Builds:** `writers/notes.py`. It calls `AI_COMPLETE` as the transform service and inserts the planted PII after the model writes each note (Decision 6).
- **With your OK at each point:**
  1. The first 20 notes, to check the cost against the estimate.
  2. The rest.

### 14b. Call transcripts

**Built 2026-12-10, at your request; every AI run is pending.** A new source, 14 in the spec: recorded client calls from a stand-in call recording system, one JSON record per call, linked to the client and the household's primary advisor. It gives the assistant the client's own words beside the advisor's notes, searchable and queryable by client, advisor and date. 9 tests pass, with the model call stubbed.

- **Builds:** `writers/calls.py`, which shares the notes' model call and `{{PII}}` approach; `snowflake/bronze/phone.sql`, the `PHONE_CALLS` table with its PII tag; a `write_calls` task in the daily flow; and `wealth calls`. `run-dates --notes` writes both.
- **Volume:** about 270 calls over the history, about 2 a business day, then about 1 a day. About three in ten open with an identity check that carries planted PII. The first call on 2026-09-02 is Dana Whitfield's, with her advisor, for the samples and the demo.
- **Cost:** transcripts run longer than notes, about 900 tokens each, so roughly 2 to 3 credits for the history on `claude-sonnet-4-5`. `wealth calls --max-calls 5` checks it first.
- **With your OK:** the first 5 calls, then the rest.

### 15. README and spec updates

**Drafted 2026-12-10, for your review.** The spec's dates moved to the demo's calendar, by hand, to the dates the generators use. Its sources now list Yahoo Finance for prices and dividends, the probe's filing columns, the actions file, the holiday seed, the restated file's arrival and the `{{PII}}` approach. The README has every change in the design plan's list except two: the streaming producer's default business date, and the Why Snowflake claim that research data needs no ingestion. Both are open questions. The design plan's Part F samples still use December dates and illustrative values. You decided on 2026-12-10 that they, and the spec's samples, use real values and prices wherever they can: they get refreshed from the backfill's real files once it has run.

**Updated 2026-12-10, with your answers.** The streaming producer defaults to the first trading day after the demo's today. The Why Snowflake row says the no-ingestion claim covers the filings, and why prices come through a pipeline. Concentration is measured per household, and a breach is an alert in `ALERTS`. The Whitfield statement is dated 2026-03-02, the day of Dana's risk assessment. COPY's first error loses its quoted text before it reaches the audit. Call transcripts are a new source (step 14b). The 14-company replacement (step 16) has a Caveats entry, whose list of new companies is filled in from the probe.

The list in the design plan's "Docs to update" section, plus step 2 in the README's Getting started.

### 16. Replacing 14 companies in the universe

**Done 2026-12-10.** You ran the probe: the rule fails exactly the 14, and the picks are DELL, PANW, SNDK, ANET, STX, ADI, WDC, GLW, TJX, VRTX, PLD, SPGI, PH and FTNT (design plan, Part A, Results). After the price download, SPGI and SNDK were dropped for a split, and the next two that pass, MPC and SYK, took their places (Decision 8). `universe.csv` is swapped and 266 tests pass. You decided to replace the 14 S&P 100 members whose filing text the assistant can't use with "the next 14 on the top 100 that have the docs", and to explain why in the Caveats.

- **The rule:** S&P 500 members on 2026-09-09 not already in the universe, one class per company, ranked by market value on 2026-09-09. Walking down, a company is picked if its last two 10-Ks each have Item 1A and Item 7 longer than 5,000 characters, neither over 1,000,000 (a split that swallowed the filing), the listing has a close for it on or before 2026-03-09 and on 2026-09-09, no daily move over 40% in the window, and `COMPANY_INDEX` gives the same CIK on a US exchange. The first 14 picked replace the 14.
- **The list:** Wikipedia's S&P 500 article at revision 1373104626, saved 2026-09-04, the newest at or before 2026-09-09. Its CIKs match `universe.csv` for all 99 companies then in it. The Wayback Machine's copies of index-weight pages weren't reachable, so market value comes from the listing itself: shares outstanding on the cover of the latest report filed by 2026-09-09, times that day's close.
- **Builds:** `snowflake/tests/probe_universe.sql`, read-only, as ACCOUNTADMIN, run with `--enable-templating STANDARD` so the `&` in company names is kept. It first checks that its filings rule fails exactly the 14, then lists the columns of `SEC_REPORT_ATTRIBUTES` and `SEC_REPORT_INDEX`, which the market value query assumes, then each candidate's checks, then the ranking with the 14 picks.
- **Already done, since BNY leaves either way:** the `BK` ticker variant, the `BK`-to-`BNY` alias and the rename date are gone.
- **After the probe, with the picks:**
  1. Swap the 14 rows in `universe.csv`, with the source "S&P 500 on 2026-09-09: Wikipedia revision 1373104626, ranked by market value from the Marketplace listing". Done.
  2. `portfolios.RESTRICTIONS`: `no_fossil_fuels` named XOM, CVX and COP, all leaving, so it's removed (done 2026-12-10). MPC, a refiner, came in later; a restriction on one company isn't worth keeping. `no_tobacco` and `no_defense` remain.
  3. `test_universe.py`'s membership checks, the README's Caveats list, and the design plan's Part A. Done.
  4. `wealth check-market` over the downloaded history, for splits among the picks, before the backfill. A split stops the flow (Decision 8). First run 2026-12-10: SPGI and SNDK failed and were swapped for MPC and SYK, and BKNG and FDX, original members, were dropped (step 5). The new download passes (2026-12-10).
- **Done when** the universe has 97 companies whose filings all pass the rule and whose prices pass `check-market`, and the tests pass.
