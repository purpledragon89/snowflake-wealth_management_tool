# Step 2 plan: data sources

Step 2 connects the Marketplace data, fetches real closing prices and dividends from Yahoo Finance, and builds the Python generators that Prefect runs to deliver the synthetic sources into bronze. This plan covers what each source is, how it gets into Snowflake, and what one record looks like at each stop: the file on the landing stage, the row in bronze, and the row that silver's staging view will make of it.

Field definitions, volumes and the full list of planted problems are in [specs-data-sources.md](specs-data-sources.md). This plan doesn't repeat them. The samples here still use the spec's December dates. Decision 1 moved the demo 13 weeks back, so each date moves back when the build step that generates it is built, and the spec moves in build step 15.

## What step 2 builds

| Piece | Where | Runs as |
|---|---|---|
| The Marketplace database, for SEC filings, mounted and granted to the transform service | Snowsight once, then `snowflake/platform/08_marketplace.sql` | You, as ACCOUNTADMIN, which owns the shared database (README: Who creates what) |
| Bronze tables and `LOAD_AUDIT`, with PII tags and the AML-only policy on the flags tables, plus the two market data tables | `snowflake/bronze/`, one file per source | SYSADMIN |
| The market data fetcher: each trading day's closes, dividends and splits, from Yahoo Finance through yfinance to the batch stage | `pipeline/` | Prefect, with no key. The ingest service delivers the files. |
| The market holiday calendar, a seed that the fetcher and dbt both read | `dbt/seeds/market_holidays.csv` (written) | Transform service, through `dbt seed` |
| Access mappings, loaded into `GOVERNANCE.ACCESS` | `snowflake/platform/09_mappings.sql`, after the generator writes the files | SECURITYADMIN |
| dbt seeds and `PRICES_DAILY` | `dbt/` | Transform service |
| Generators and Prefect flows | `pipeline/` | Prefect: the transform service reads and generates, the ingest service delivers |
| Tests | `snowflake/tests/test_step2.sql`, `pipeline/tests/` | |

Step 2 leaves out:

- **Silver's staging views and tables,** except the two market data staging views and `PRICES_DAILY`, which the generators need (Part D). The rest are step 3. This plan previews them so you can review the whole path.
- **The streaming producer.** It has its own step.
- **The end of the daily flow:** `dbt source freshness` and the silver and gold builds. Step 3 adds them.

## Decisions to make first

### 1. The demo runs on the listing's date, about three months behind, with closing prices from Yahoo Finance

**Decided 2026-12-09, and revised the same day after the probe** (Part A, Results): the free listing's latest close and its latest filing were both 2026-09-09, 91 days behind. The first decision was option C alone, keeping the real calendar. Once the filings proved to lag the same quarter, the calendar moved back too (option A's calendar), and prices stayed with Yahoo (option C's source).

The listing's Marketplace page says the free tier gives access to its core datasets "with a one-quarter (3-month) lag". The paid tier has no lag. The daily flow needs yesterday's real close each morning to value the custodian files, so on the free tier it can't run on the real calendar. The listing is titled "Snowflake Curated Data (Free)" on the Marketplace, and Snowflake's guides call it "Snowflake Public Data (Free)". The probe confirms that they're the same listing and finds the latest close.

| Option | How it works | Trade-off |
|---|---|---|
| **A. Run the demo behind the real calendar (chosen for the calendar)** | The demo's today is the listing's latest date, read at the start of each run rather than set as a fixed offset, so a lag that jumps once a quarter is followed too. | Every date in the spec and README moves back 13 weeks. Prices could then be read in place, at no cost (but see below). |
| B. Paid listing | Real closes through yesterday, still read in place | What a production build would do: no pipeline at all. It costs money, and it's unverified whether a trial account can buy a paid listing. |
| **C. Fetch every close from an outside source (chosen for prices)** | Each trading day, a Prefect task fetches the closes (Decision 7), lands them on the batch stage as a file, and the usual `COPY` path loads them into bronze. The fetcher is never asked for a date after the demo's today. | Prices are no longer read in place: they get a landing path, a bronze table and an outside source's terms. |

**Why every source stops at the listing's date.** December prices next to September filings would mislead: an advisor could see a stock react to news in a 10-K the assistant can't find yet. Running everything as of one date keeps every answer consistent with what was public on that date. The README states it as the first caveat.

**Why prices still come from Yahoo, now that the listing has every close the demo needs:**

- **Dividends.** The listing has none, and real dividends come with Yahoo's prices (Decision 3). Reading prices from the listing would still leave a Yahoo fetch for dividends, with `BRK.B` in one source and `BRK-B` in the other.
- **What "close" means.** The listing's only close is `Post-Market Close`, which may be the price at the end of after-hours trading, not the 4:00 p.m. closing auction. That's unverified, and custodians value positions at the official close.
- **It's built and tested,** and one source means one definition of close and one split treatment.
- **The trade-off:** two outside dependencies, Yahoo and the listing, where reading in place would have one. A paid listing would remove both the lag and the fetch.

**The demo's today** is the latest date of SPY's close in the listing, read by the transform service at the start of each run. One place defines it, and every model that would otherwise use `CURRENT_DATE()` uses it instead (build step 6). Timestamps the platform writes itself, such as `_loaded_at`, the load audit and access history, stay real, so there are two clocks.

**The history window moves back 13 weeks,** to 2026-03-09 through 2026-09-04, which is still 126 trading days, and keeps every date's weekday. The daily flow starts on 2026-09-08, after Labor Day. The spec's dates move by hand, not by a straight 91-day shift, which can land on a holiday: 2026-12-07 would become 2026-09-07, Labor Day.

**Every close comes from the one outside source, not only the latest quarter.** A split source (the Marketplace for older history, the outside source for recent days) would mean two definitions of "close", two ticker formats and two split treatments, with a seam where they meet. With one source there's nothing to reconcile.

**The Marketplace keeps the SEC filings.** The probe found that they lag the same quarter as the prices, which is what moved the demo's calendar. On the demo's date, every filing the listing has was public.

**The fetch runs in Prefect, not inside Snowflake.** In production, a firm would license its prices. It would read them from a paid listing, or have a Python procedure call the vendor's API through an external access integration, with the key in a Snowflake secret and a network rule that allows only the vendor's host. Trial accounts don't offer external network access, so the fetch runs in Prefect on my machine. The fetcher's only output is a file on the batch stage, so changing the source or moving the fetch into Snowflake later changes nothing downstream.

How to defend it: every answer is as of one date, the latest the licensed listing covers. Prices go through an audited landing path because they come with dividends and a known definition of close, and the README says the demo runs three months behind.

### 2. When the restated positions file arrives

The spec plants `positions_2026-11-20_v2.csv.gz` but doesn't say when it arrives.

- **Recommended:** it arrives with the next business day's files. It differs from v1 only in one position's cost basis. No test can tell which cost basis is right, so the planted problem tests exactly one thing: silver takes the latest version, even when it arrives late. Gold then has to rebuild a date that's already built, which is a real custodian pattern worth showing.
- **The alternative, and why not:** v1 could carry an error that a test catches. But the backfill stops at the first failed date, so v2 would never arrive.

### 3. Dividends are real, from the same source as the closes

**Decided 2026-12-09.** The free listing has no dividend history, so this plan first made dividends synthetic. yfinance returns each dividend's ex-dividend date and amount with the prices (Decision 7), so the ledger uses the real ones:

- **Who gets paid:** accounts holding the security at the end of the day before the ex-dividend date.
- **How much:** quantity times the amount, as a `DIVIDEND` transaction.
- **When:** on the tenth trading day after the ex-dividend date. Yahoo doesn't give pay dates, so this one is made up, and the README's simplifications say so. Most large US companies pay between a few days and four weeks after the ex-dividend date.
- **Late postings:** Yahoo sometimes shows a dividend a few days late. Each day's fetch reads back over the last ten trading days, so a late dividend is still seen before its pay date (Part G).
- **What it costs:** one more small file a day, through the same landing path as the closes.

### 4. Which role the generator uses

The generator reads `PRICES_DAILY`, `LOAD_AUDIT` and, later, the streamed trades, and calls `AI_COMPLETE` for notes. All of that is the transform service's access. The ingest service delivers the files. The alternative is a read-only generator role. That's more accurate, but it means one more role, key and set of grants. I recommend reusing the transform service and noting it next to the existing security caveat about service keys.

### 5. The load audit reveals which days had a flag

The README says the audit doesn't show when a flag was raised. File names don't, but row counts do: a flags file with one row loaded was a flag day. Only the transform service and admins read `LOAD_AUDIT`, and both can already read flags. So the fix is in the README and in later views:

- Correct the README's claim.
- Any view built on the audit leaves out the row counts for the compliance source.

### 6. Where planted PII goes in model-written notes

For each note the generator picks for planted PII (about one in ten), the prompt asks the model to write a sentence containing the placeholder `{{PII}}`. Python then replaces it with a tax ID, account number, phone number or date of birth in one of the planted formats. The model writes the natural sentence, and Python knows exactly which notes hold PII, and in which format. The redaction test can then require every one to be caught.

### 7. Prices and dividends come from Yahoo Finance, through yfinance

**Decided 2026-12-09.** This is a personal, non-commercial project. yfinance is an open-source Python library, not affiliated with Yahoo, that reads Yahoo Finance's public endpoints. Its own documentation says it's meant for research and education, and that Yahoo's data is for personal use.

**What it gives this project:**

- **No sign-up and no key,** so no secret sits on my machine for it.
- **Tickers in the universe's format.** Yahoo writes Berkshire as `BRK-B`, so the universe needs no `provider_ticker` column.
- **Dividends and splits with the prices.** One `yf.download` call with `actions=True` returns all three.
- **Light use.** A download makes about one request per ticker, so each day costs about 101 requests, and the six-month backfill about the same.

**What it costs, and how the plan handles each:**

| Cost | Handling |
|---|---|
| **Not unlimited.** Yahoo publishes no rate limits and throttles by IP address, and yfinance raises `YFRateLimitError` when that happens. | About 101 requests a day is light use. A throttled fetch waits and retries, like an unpublished close (Part G). |
| **Unofficial.** Yahoo can change its endpoints at any time, and yfinance has broken and been patched several times. Current releases depend on `curl_cffi` to keep working. | The version is pinned in `uv.lock`. A break shows up as the fetch step failing, never as wrong data, and the fix is upgrading the pinned version. If yfinance stops working for good, Massive's free plan is the fallback. Its terms allow personal use and it needs a key. Switching changes only the fetcher and the staging views. |
| **`auto_adjust` now defaults to `True`,** which replaces Close with a dividend-adjusted price | The fetcher always passes `auto_adjust=False`, and a pytest checks that it does. |
| **Yahoo's Close is split-adjusted,** even with `auto_adjust=False` | Decision 8 |
| **No pay dates for dividends** | Decision 3 |
| **Yahoo's figures carry float noise,** such as `231.17999267578125` | Staging rounds prices to four decimals, and rounds the close that valuations use to the cent. A test fails any ticker whose closes are off a whole cent on two or more days, which is how a history divided by a later split shows. One such day is a quirk, such as PLTR's half-cent close of 137.415 on 2026-05-21, and the rounding absorbs it (decided 2026-12-10). |
| **The data can't be republished** | No price data is committed. That includes the pytest fixtures, which use made-up prices, and `pipeline/out/`, which goes in `.gitignore`. The README shows only a few illustrative rows. |

How to defend it: for a personal demo, an unofficial library over a free source is fine as long as the pipeline fails loudly when it breaks. A firm would license its prices (Decision 1).

### 8. A split stops the flow

Yahoo's Close is adjusted for every split after its date, even with `auto_adjust=False`. With no split in the window, that's exactly the price the shares traded at. So:

- **Before the first run,** the backfill's download lists the splits in the window, and any universe company that split is dropped, as the README allows. This replaces the close-ratio heuristic in Part A.
- **After that,** a split for a universe ticker in any day's file fails the flow. Corporate actions aren't processed, so a split would otherwise double or halve a position's value without any error. If it happens, the simple fix is in the ledger: multiply the quantity by the split ratio and leave the total cost basis as it is.
- **Each date's prices are fetched once** (Part G), so a later split can't rewrite a close that's already recorded.
- **Bad values still get caught.** A dbt test on `PRICES_DAILY` fails if any close moves by more than 40% from the previous trading day. With no splits, that's almost certainly bad data, which Yahoo occasionally serves.
- **Adj Close is kept in bronze** for reference, and nothing reads it.
- **Found in the download, 2026-12-10:**
  - **Yahoo records a spin-off as a split,** with a fractional ratio, and adjusts the earlier closes by it: FDX 1.241 on 2026-06-01 (FedEx Freight) and SPGI 1.057 on 2026-07-01. A spin-off is treated as a split.
  - **A split after the window, before the download, divides the whole history,** as SNDK's 8-for-1 did. It's in no actions file in the window, so the sign is closes off a whole cent, such as 588.73 / 8 = 73.59125. `check-market` and a dbt test fail any ticker with closes off a whole cent on two or more days. One such day is a quirk, such as PLTR's half-cent close on 2026-05-21, and staging rounds the close to the cent.
  - **Dropped:** BKNG (25-for-1 on 2026-04-06) and FDX, S&P 100 members, with no replacement; SPGI and SNDK, two of the step 16 picks, replaced by the next two that pass, MPC and SYK (decided 2026-12-10). The universe is 97 companies and four ETFs, 101 tickers.
  - **The same lag applies going forward.** The demo runs about 91 days behind, so a split today is already in the closes Yahoo sends for business dates up to three months before it, and the split in the actions file arrives only when the demo reaches its date. Until then, the closes drop by the ratio from one business date to the next. The 40% test catches a split of 5-for-3 or more, and the whole-cent test most others, such as a 3-for-2, within a few days. Not built: a check of each day's download against splits after its business date.

### 9. Trading days come from a holiday file in the repo

**Decided 2026-12-09.** With an outside source, an empty response on a weekday could mean a holiday, or a close that isn't published yet. A small reference file tells them apart.

`dbt/seeds/market_holidays.csv`, already written, holds every NYSE full-day closure and early close for 2026 through 2028, copied from the NYSE's own announcement. The other US stock exchanges follow the same calendar. `dbt seed` loads it into `SILVER.MARKET_HOLIDAYS`, and the fetcher reads the same file, so there's one copy, like the fee schedule.

```text
market_date,status,close_time_et,name,source
2026-11-26,CLOSED,,Thanksgiving Day,"NYSE Group release, 2025-12-23"
2026-11-27,EARLY_CLOSE,13:00,Day after Thanksgiving,"NYSE Group release, 2025-12-23"
```

How a date is read:

| The date is | So |
|---|---|
| A Saturday, a Sunday, or a `CLOSED` row | Not a trading day. It's never fetched, and no files are written for it. |
| A trading day whose close hasn't passed by two hours: 4:00 p.m. Eastern, or the row's `close_time_et` on an early close | Not closed yet. The flow waits, without an error. |
| A trading day after that, with no data | Not published yet, or throttled. The fetch retries, then fails. |
| In a year the file doesn't cover | The flow fails, so a missing year can't make its holidays look like trading days. The file covers through 2028. |

- **Unscheduled closures** are added by hand. The NYSE's national day of mourning on January 9, 2025 is an example. Until the row is added, that date looks like a trading day with no data, so the flow retries and then fails, and a person adds the row. It fails loudly, never silently.
- **Why a file and not a package** such as `exchange_calendars`: a package's holidays change with its version. The file can be read in the repo and in Snowflake, and SQL tests can join to it.
- **The streaming producer** uses the same file to stop ticks at an early close.
- **Tests:** every row is a weekday, no date repeats, and each year has at least nine closures. 2028 has nine, because New Year's Day falls on a Saturday. Against the data: every trading day in the window has 103 closes, and no close falls on another date.

## Order of work

The steps, with what each one builds, tests and needs your approval for, are in [build-plan-step2.md](build-plan-step2.md).

If time runs short, cut notes to about 300, give each household one statement version, and leave the decoy patterns for later.

## Part A: Marketplace

1. **Get the listing in Snowsight**, as your admin user with the ACCOUNTADMIN role. Step 1's `01_account.sql` and the README's "Who creates what" leave Marketplace listings to ACCOUNTADMIN, which then owns the shared database, so no other role needs `IMPORT SHARE` or `IMPORT LISTING`.
   1. Go to Marketplace and search for "Snowflake Curated Data (Free)". A guide gives the listing ID as `GZTSZ290BV255`.
   2. Select **Get** and accept the terms.
   3. Keep the default database name and note it. The SQL form, `CREATE DATABASE … FROM LISTING`, works only after the terms are accepted, and accepting them may need Snowsight, so the first time is done by hand.
2. **`08_marketplace.sql`**, run as ACCOUNTADMIN, checks that the database (`SNOWFLAKE_CURATED_DATA_FREE`) exists and runs `GRANT IMPORTED PRIVILEGES ON DATABASE <db> TO ROLE TRANSFORM_SERVICE`. Only the transform service reads it, through dbt sources. Everyone else reads the silver copies (`FILINGS`, `FILING_CHUNKS`).
3. **Probe.** These queries print `INFO:` lines and record their results in this plan. The first row is the gate for Decision 1. The checks on ETFs, share classes, splits and the meaning of "close" now run against yfinance (Part G). They'd come back here only if the listing turned out to be current.

| Question | How |
|---|---|
| Which tables and columns exist | `SHOW TABLES IN DATABASE`, then `DESCRIBE` the price, filing index, filing text and company index tables |
| **The gate:** how far behind the prices are | `MAX(date)` for SPY's close. More than one trading day behind means yfinance (Decision 1). |
| Whether the filings lag too | `MAX(filed_date)` in the filing index, and whether AAPL's 10-K filed in late October 2026 is there |
| Filing text | For AAPL, the last two 10-Ks it has: their dates, the text length, and whether the `Item 1A` and `Item 7` headings can be found |

```sql
-- How far behind the free listing is (expected names; confirmed by SHOW TABLES)
SELECT MAX(date) AS latest_close,
       DATEDIFF(day, MAX(date), CURRENT_DATE()) AS days_behind
FROM <db>.<schema>.STOCK_PRICE_TIMESERIES
WHERE ticker = 'SPY' AND variable_name = 'Post-Market Close';
```

### Results, 2026-12-09

Run with `snowflake/tests/probe_marketplace.sql`, read-only, as ACCOUNTADMIN.

- **The database** is `SNOWFLAKE_CURATED_DATA_FREE`, schema `PUBLIC_DATA_FREE`, 372 views. It's the listing Snowflake's guides call "Snowflake Public Data (Free)": its origin is `CYBERSYN.MARKETPLACE_PUBLIC_DATA_FREE`.
- **The gate:** the latest close for SPY, AAPL and `BRK.B` is 2026-09-09, 91 days behind. Prices come from yfinance (Decision 1).
- **Filings lag the same quarter.** `SEC_CORPORATE_REPORT_INDEX` and `SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES` both end at 2026-09-09. Apple's latest 10-K in the listing is FY2025, filed 2025-10-31; the FY2026 one filed in late October 2026 isn't there yet. So the year-over-year comparison for Apple is FY2025 against FY2024. (`SEC_REPORT_INDEX`, a different dataset, runs to 2026-11-30.)
- **Filing text comes split by item, for most companies.** `SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES` has one row per item, with `ITEM_NUMBER` such as `PART I, Item 1A` and `PART II, Item 7`, `ITEM_TITLE`, and the text as `PLAINTEXT_CONTENT` and `HTML_CONTENT`. Apple's Item 1A runs about 68,000 characters and Item 7 about 93,000. Across the universe's 99 companies, the last two 10-Ks of 85 have both items at a useful length. The other 14 need a decision in the filings step:
  - **Seven put sections in an exhibit.** JPM, USB, WFC, BNY, IBM, CVX and DE have an Item 7 of 77 to 284 characters, and USB, WFC and BNY an Item 1A that short too: a cross-reference to the annual report filed as an exhibit, which this table doesn't hold.
  - **Six have only one 10-K since 2024 in the item table:** GE, INTC, MCD, C, MS and COP. Some of their Item 7s run to millions of characters, which looks like a split that swallowed the rest of the filing.
  - **ExxonMobil changed CIK.** It reorganized under a holding company on 2026-07-01 (an 8-K12B). `COMPANY_INDEX` gives the new CIK, 0002115436, but every 10-K so far is under the old one, 0000034088. Joining XOM to its filings needs a predecessor mapping, like the ticker aliases.
  - **The options,** for the filings step: find the items in the full text with a regular expression for these 14 only, fetch the exhibit from EDGAR, or leave them out of the risk-language comparison and say so. Silver's test checks every 10-K for both items with a minimum length, so the gaps show up as failures, not as silently empty answers.
  - **Decided 2026-12-10: replace them.** The 14 leave the universe, and the next 14 largest S&P 500 companies on 2026-09-09 whose filings pass the same rule take their place (build plan, step 16; `snowflake/tests/probe_universe.sql`).
  - **Probe results, 2026-12-10.** The rule fails exactly the 14 above. By market value on 2026-09-09, the picks are DELL ($340B), PANW, SNDK, ANET, STX, ADI, WDC, GLW, TJX, VRTX, PLD, SPGI, PH and FTNT ($116B). Passed over on the way: KLAC, CRWD and MRVL for a daily move over 40%, which in the listing's unadjusted closes most likely means a split; WELL, ETN and PGR for filings without both items; NEM and CB for an item over a million characters. The next that would pass were MPC, SYK and ADP. After the price download, SPGI and SNDK were dropped for a split (Decision 8), and MPC and SYK took their places. The probe's market-value query guessed the columns of `SEC_REPORT_ATTRIBUTES` and `SEC_REPORT_INDEX` correctly.
- **Share classes are written two ways in the same listing.** The price view writes `BRK.B`; `COMPANY_INDEX` writes `BRK-B`, like Yahoo and the universe. The CIK lookup matches the universe's ticker as it is, on US exchanges only, because other exchanges reuse tickers such as `ABT` and `MRK`.
- **The columns** of the views silver will read: `SEC_CORPORATE_REPORT_INDEX` (`CIK`, `COMPANY_NAME`, `ADSH`, `FILED_DATE`, `FORM_TYPE`, `FISCAL_PERIOD`, `FISCAL_YEAR`), `SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES` (as above, plus `CIK`, `ADSH`, `FILED_DATE`, `FORM_TYPE`, `FISCAL_YEAR`), and `COMPANY_INDEX` (`COMPANY_ID`, `COMPANY_NAME`, `CIK`, `PRIMARY_TICKER`, `PRIMARY_EXCHANGE_CODE`, among others).

## Part B: Snowflake objects (`snowflake/`)

### Bronze tables

Every CSV column is text. Every batch table ends with the four file columns. Columns holding account numbers are tagged in bronze too, and whole JSON records with personal data are tagged `RAW_RECORD`, which masks them for everyone but the transform service.

```sql
CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CUSTODIAN_POSITIONS (
  business_date       VARCHAR,
  account_number      VARCHAR WITH TAG (GOVERNANCE.TAGS.PII = 'ACCOUNT_NUMBER'),
  ticker              VARCHAR,
  quantity            VARCHAR,
  cost_basis_total    VARCHAR,
  market_value        VARCHAR,
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
);

CREATE TABLE IF NOT EXISTS WEALTH.BRONZE.CRM_CLIENTS (
  raw                 VARIANT WITH TAG (GOVERNANCE.TAGS.PII = 'RAW_RECORD'),
  _file_name          VARCHAR,
  _file_row_number    NUMBER,
  _file_last_modified TIMESTAMP_NTZ,
  _loaded_at          TIMESTAMP_LTZ
);
```

| Table | Columns (besides the four file columns) | Tags and policies |
|---|---|---|
| `CRM_CLIENTS`, `CRM_HOUSEHOLDS`, `CRM_NOTES` | `raw VARIANT` | `raw` tagged `RAW_RECORD` |
| `CRM_ADVISORS`, `CRM_BRANCHES` | `raw VARIANT` | None: employee and office data |
| `CUSTODIAN_ACCOUNTS` | The nine columns of the accounts file | `account_number` tagged `ACCOUNT_NUMBER` |
| `CUSTODIAN_POSITIONS` | The six columns of the positions file | `account_number` tagged `ACCOUNT_NUMBER` |
| `CUSTODIAN_TRANSACTIONS` | The twelve columns of the transactions file | `office_code` and `account_no` tagged `ACCOUNT_NUMBER` |
| `COMPLIANCE_FLAGS` | The nine columns of the flags file | `account_number` tagged; `AML_ONLY` on `flag_id` |
| `COMPLIANCE_FLAG_TRANSACTIONS` | `flag_id`, `transaction_id` | `AML_ONLY` on `flag_id` |
| `YAHOO_PRICES` | The eight columns of the prices file | None: public market data |
| `YAHOO_ACTIONS` | The four columns of the actions file: dividends and splits | None: public market data |
| `LOAD_AUDIT` | Typed columns, written by the flow, not loaded from files (below) | None |

The market data tables are named for their source, like every other bronze table. They load like the custodian files: CSV, every column as text, matched by header name.

The existing grants already cover them. The ingest service inserts into any new bronze table, and the transform service reads it (step 1, `06_grants.sql`).

The streaming tables come with the streaming step.

### Loading

The flow loads exactly the files it delivered in that run, listed with `FILES`, so a v2 file for an earlier date loads in the run that delivers it.

```sql
-- CSV: columns matched by header name
COPY INTO WEALTH.BRONZE.CUSTODIAN_POSITIONS
  FROM @WEALTH.LANDING.BATCH_STAGE
  FILES = ('custodian/positions/2026-12-07/positions_2026-12-07_v1.csv.gz')
  FILE_FORMAT = (FORMAT_NAME = 'WEALTH.LANDING.CSV_WITH_HEADER')
  MATCH_BY_COLUMN_NAME = CASE_INSENSITIVE
  INCLUDE_METADATA = (_file_name = METADATA$FILENAME, _file_row_number = METADATA$FILE_ROW_NUMBER,
                      _file_last_modified = METADATA$FILE_LAST_MODIFIED, _loaded_at = METADATA$START_SCAN_TIME)
  ON_ERROR = SKIP_FILE;

-- JSON: one VARIANT, with the file columns added by the query
COPY INTO WEALTH.BRONZE.CRM_CLIENTS (raw, _file_name, _file_row_number, _file_last_modified, _loaded_at)
  FROM (SELECT $1, METADATA$FILENAME, METADATA$FILE_ROW_NUMBER,
               METADATA$FILE_LAST_MODIFIED, METADATA$START_SCAN_TIME
        FROM @WEALTH.LANDING.BATCH_STAGE)
  FILES = ('crm/clients/2026-12-07/clients_2026-12-07_v1.json.gz')
  FILE_FORMAT = (FORMAT_NAME = 'WEALTH.LANDING.JSON_LINES')
  ON_ERROR = SKIP_FILE;
```

### Load audit

| Column | Type | Sample |
|---|---|---|
| `file_name` | VARCHAR | `custodian/positions/2026-12-07/positions_2026-12-07_v1.csv.gz`: the path within the stage, as the manifest and `METADATA$FILENAME` write it. COPY's result puts the stage's name in front (`batch_stage/custodian/...`), which the flow strips. |
| `source`, `entity` | VARCHAR | `custodian`, `positions` |
| `business_date` | DATE | 2026-12-07 |
| `file_version` | NUMBER | 1 |
| `status` | VARCHAR | `LOADED`, `REJECTED` (COPY skipped the file) or `TRUNCATED` (rows loaded differ from rows expected) |
| `rows_expected` | NUMBER | 5,612, from the generator's manifest |
| `rows_parsed`, `rows_loaded` | NUMBER | 5,612 and 5,612, from COPY's result |
| `first_error` | VARCHAR | Empty |
| `flow_run_id` | VARCHAR | Prefect's flow-run ID |
| `audited_at` | TIMESTAMP_TZ | 2026-12-08 07:05:31 -07:00 |

A date is complete when every file in its manifest has a `LOADED` row.

COPY reports each file it was given, with one of three statuses (step 2 test, 2026-12-09):

- **`LOADED`:** the flow writes `LOADED`, or `TRUNCATED` if the rows loaded differ from the rows expected. A header-only file is `LOADED` with 0 rows.
- **`LOAD_FAILED`:** the flow writes `REJECTED` with `first_error`. Load history doesn't record the file, so a rerun tries it again.
- **`LOAD_SKIPPED`,** with the error "File was loaded before.": a rerun of a file that already loaded. `errors_seen` is 1, so the flow goes by the status, not the error count. If the file already has a `LOADED` row, the flow writes nothing. If it has none, because an earlier run stopped between COPY and the audit, the flow counts that file's rows in bronze through the transform connection and writes `LOADED` or `TRUNCATED` from the count. Bronze keeps the rows for good, while COPY's history lasts only 14 days.

### Mappings

The world generator writes the four mapping CSVs to `pipeline/out/mappings/`. `snowflake/run_step2.sh` then runs these as SECURITYADMIN:

1. `snow stage copy` uploads the files to `@GOVERNANCE.ACCESS.MAPPINGS_STAGE`.
2. `09_mappings.sql` replaces each table in one statement:

```sql
INSERT OVERWRITE INTO GOVERNANCE.ACCESS.ADVISOR_HOUSEHOLD
SELECT $1, $2, $3
FROM @GOVERNANCE.ACCESS.MAPPINGS_STAGE/advisor_household.csv
  (FILE_FORMAT => 'GOVERNANCE.ACCESS.MAPPINGS_CSV');
```

`INSERT OVERWRITE` empties and refills the table in one transaction. A rerun gives the same result and doesn't depend on COPY's load history. SECURITYADMIN's credentials never reach Prefect.

## Part C: Generators and Prefect

### Project layout

```text
pipeline/                      uv project: prefect 3, snowflake-connector-python, yfinance, faker,
                               fpdf2, pydantic-settings, dbt-snowflake, pytest. Versions pinned in
                               uv.lock, because a new Faker version changes the names it generates
                               and a new yfinance version can change what it returns.
  .env.example                 copied to .env, which git ignores
  out/                         generated and fetched files before upload; git ignores it
  src/wealth_pipeline/
    config.py                  settings from .env: account, key paths, WORLD_SEED, scale
    trading_calendar.py        trading days and close times from dbt/seeds/market_holidays.csv (Decision 9)
    delivery.py                how every source writes files: stage path, gzip with a fixed
                               header, atomic writes, and the manifest, written last
    market.py                  fetches a date's prices, dividends and splits with yfinance;
                               writes their files (Part G)
    rng.py                     seeded random generators (below)
    snowflake_io.py            one connection per service user; put, copy_and_audit, query
    world/                     generated once from WORLD_SEED: branches, advisors, associates,
                               households, clients, accounts, model portfolios, starting holdings
    sim/
      ledger.py                replays every business date from the start of history
      patterns.py              suspicious-activity patterns and decoys
      crm_changes.py           the few CRM changes each day
    planted.py                 every planted problem: which records, which format, how many
    writers/                   turn a day's state into files and apply planted.py:
                               crm, custodian, flags, notes, ips_pdf, mappings
    flows/                     first_run, catch_up, daily_batch, ips_documents
    serve.py                   serves the deployments to the local Prefect server
  tests/
dbt/                           profiles read key paths from the environment
  seeds/                       universe, ticker_aliases, fee_schedule, label_maps, market_holidays
  macros/generate_schema_name.sql
                               schemas are exactly SILVER, GOLD, AML and AI, not <target>_SILVER
  models/staging/<source>/     _<source>__sources.yml and stg_<source>__<entity> views, in SILVER
  models/silver/               entity tables such as prices_daily, in SILVER
  models/gold/, aml/, ai/      one folder per schema
snowflake/                     admin-run SQL: everything dbt doesn't build
  platform/                    step 1's scripts, 08_marketplace.sql, 09_mappings.sql
  bronze/                      one file per source: custodian, crm, compliance, yahoo, load_audit
  tests/                       test_step1.sql, test_step2.sql
  run_step1.sh, run_step2.sh
```

```text
# .env.example
SNOWFLAKE_ACCOUNT=<orgname>-<accountname>
SVC_INGEST_KEY=~/.snowflake/keys/svc_ingest.p8
SVC_TRANSFORM_KEY=~/.snowflake/keys/svc_transform.p8
MARKETPLACE_DB=<database name from Part A>
HISTORY_TRADING_DAYS=126
WORLD_SEED=20261207
```

### Flows

```text
first_run                     manual, once
  dbt seed
  world               -> writes the mapping files and prints the command to load them as SECURITYADMIN
  ips_documents       -> PDFs to LANDING.DOCS_STAGE
  catch_up            -> from the first day of history

catch_up                      scheduled every weekday at 07:00 Mountain; manual for the backfill
  finds the last business date whose files all loaded (LOAD_AUDIT, read as transform),
  then runs daily_batch for each later trading day up to yesterday, oldest first,
  and stops at the first failure

daily_batch(business_date)    also runnable by hand for one date
  Market data first, because every synthetic file is valued at the day's close:
  1 fetch_market      local       prices, dividends and splits for the date (Part G); skipped if the
                                  date's files are already on the stage; when a trading day returns
                                  no prices yet, retries 8 times, 30 minutes apart
  2 load_market       ingest      PUT, then COPY and audit the two market files
  3 record_closes     transform   dbt build --select stg_yahoo__prices stg_yahoo__actions prices_daily
                                  --vars through_date; fails unless all 101 closes were recorded,
                                  or if a universe ticker split
  Then the synthetic sources:
  4 replay            transform   reads PRICES_DAILY and the dividends (and later STREAM_TRADES);
                                  state held in memory
  5 write files       local       CRM, custodian and flags files, plus a manifest
  6 write_notes       transform   AI_COMPLETE; skipped if the date's notes file already exists
  7 upload            ingest      PUT with OVERWRITE = FALSE, so files already on the stage are skipped
  8 load_and_audit    ingest      COPY each table with FILES from the manifest, then INSERT into LOAD_AUDIT;
                                  fails unless every file is LOADED
  9 (step 3)          transform   dbt source freshness, silver build, then gold build
```

The first run loads the market data for all 126 history dates before `catch_up` generates anything. One download covers the whole window, so it takes a minute or two.

**Rules every task follows:**

- **Results aren't persisted:** `persist_result=False` and `cache_policy=NO_CACHE`. Tasks return file paths and counts, never rows, so no generated record ends up in Prefect's storage.
- **Logs never include record contents.**
- **One batch run at a time.** The `catch_up` and `daily_batch` deployments share a concurrency limit of 1, so a manual rerun can't overlap a scheduled one.
- **Missed days catch up in order.** Prefect runs only while my machine is on, so `catch_up` works through every missed date in turn. Each date's positions depend on the day before.
- **Read and generate as transform, deliver as ingest.** The ingest service can't read bronze, so anything the generator needs comes through the transform service (Decision 4). Fetching from Yahoo uses no Snowflake role and no key.

### Deterministic generation

| Rule | How |
|---|---|
| Seeds come from a hash, never from Python's `hash()` | `seed = sha256(f"{WORLD_SEED}|{entity}|{date}")`, first 8 bytes; one `random.Random(seed)` per entity and date. Python randomizes `hash()` for each process. |
| Faker is seeded per record | `Faker.seed_instance(seed)` |
| Money is `Decimal` | Rounded half up to the cent, so a replay can't drift by a cent |
| Files are byte-identical on a rerun | gzip header `mtime=0`, fixed column and key order, `\n` line endings |
| The day's state is a replay | `replay(through_date)` starts from the holdings on the first day of history and applies every day in turn. Its only inputs are the seed, `PRICES_DAILY`, the loaded dividends and, later, the streamed trades. None of them changes a recorded date: each date's market files are fetched once, and `PRICES_DAILY` only appends. So the replay never changes either. 126 days × 350 accounts takes seconds. |
| Planted problems are chosen at write time | The ledger holds clean values. The writers apply `planted.py`, so the reconciliation always works on clean numbers and every planted value is counted. |

The ledger works like this:

- **Deposits** are invested in the model portfolio the next day.
- **Rebalancing** happens when a holding drifts more than 5 points from its target.
- **Withdrawals** sell holdings to raise the cash.
- **Fees** are debited on the first business day of each quarter, from `fee_schedule.csv`.
- **Interest** is paid on cash monthly.
- **Planted patterns** reserve their accounts: a rapid-movement account makes no trades between the wire in and the wire out.
- **Concentrated positions**, planted in a few households, are never rebalanced. They feed the alerts.

### Notes and emails

- **Calls.** `AI_COMPLETE` runs as the transform service on `AI_WH`, about 10 prompts per query, through a bound `VALUES` list. It uses a JSON response format with `channel`, `subject` and `body`.
- **Prompts.** Each prompt includes the household's profile and its recent events from the replay: a sharp drop in a holding, a large deposit, a rebalance, a birthday, a change of beneficiary.
- **Planted PII** is added after the model writes the body (Decision 6).
- **Model.** `claude-sonnet-4-5`, chosen 2026-12-10 without a sample comparison (`wealth notes-sample` stays for one). Estimate the cost from the first 20 notes before running the rest. Call transcripts (spec, 14) use the same model.
- **A failed upload doesn't pay twice.** The file is written locally first, so a retry uploads that file instead of calling the model again.

## Part D: dbt in step 2

- **Sources:** the Marketplace filing tables, and every bronze table. dbt reads the market data tables from step 2 on and the rest from step 3 on.
- **Seeds**, loaded into `SILVER`:
  - `universe`
  - `ticker_aliases`
  - `fee_schedule`, which the generator reads from the same file, so there's one copy
  - `label_maps`
  - `market_holidays`, which the fetcher also reads (Decision 9)
- **`STG_YAHOO__PRICES` and `STG_YAHOO__ACTIONS`:** the only staging views in step 2, because the generators can't run without prices and dividends. Like every staging view, they parse and type but don't join or deduplicate. Each also reads the business date and version from the file name. Prices are rounded to four decimals, which removes Yahoo's float noise.
- **`PRICES_DAILY`:** incremental, insert-only, with full refresh disabled. It reads bronze through the staging view, from files the audit marks `LOADED`, so a truncated file can't record a close.

```sql
{{ config(materialized='incremental', incremental_strategy='append', full_refresh=false) }}

WITH latest AS (   -- each ticker's close from the latest loaded version of its date's file
  SELECT p.*
  FROM {{ ref('stg_yahoo__prices') }} AS p
  JOIN {{ source('bronze', 'load_audit') }} AS a
    ON a.file_name = p._file_name AND a.status = 'LOADED'
  WHERE p._business_date <= '{{ var("through_date") }}'
  QUALIFY ROW_NUMBER() OVER (PARTITION BY p.ticker, p._business_date
                             ORDER BY p._file_version DESC) = 1
)
SELECT u.ticker, l._business_date AS business_date, l.close,
       'yahoo' AS price_source, CURRENT_TIMESTAMP() AS recorded_at
FROM latest AS l
JOIN {{ ref('universe') }} AS u ON u.ticker = l.ticker
{% if is_incremental() %}
WHERE l._business_date > (SELECT COALESCE(MAX(business_date), '1900-01-01') FROM {{ this }})
{% endif %}
-- Append only complete dates: a date recorded with a missing ticker could never be fixed
QUALIFY COUNT(*) OVER (PARTITION BY l._business_date) = (SELECT COUNT(*) FROM {{ ref('universe') }})
```

`record_closes` then checks that the date it was given was recorded. The `QUALIFY` skips an incomplete date silently, so without that check a missing ticker would stop nothing.

`STG_YAHOO__ACTIONS` lists the same dividend in up to ten files, because each day's fetch reads back ten trading days (Part G). The ledger dedupes on ticker, type and date, and it uses only files dated on or before the date it's replaying. So a replay of any date sees exactly what was known that day, and a rerun gives the same result.

## Part E: Tests

**`snowflake/tests/test_step2.sql`.** It follows the step 1 pattern, and its `ZZ_TEST` objects and files are removed at the start and end. It checks:

- **Marketplace:** the transform service can read a filing, and the ingest service and the advisor role can't.
- **Bronze objects:** every table has its four file columns and its tags, both flags tables carry `AML_ONLY`, and the two market data tables carry no tags.
- **Market data loading:** a test prices file with made-up values loads into a `ZZ_TEST` copy of `YAHOO_PRICES`, one row per ticker, with the file columns filled. The ingest service can insert into it but can't read it back, and the transform service can read it.
- **CSV loading:**
  - A test file whose columns are in a different order lands in the right columns.
  - A bad date still loads, as text.
  - A row with fewer fields than the header gets its whole file skipped, the full rows too.
- **Skipped files:** a corrupt gzip file and a malformed JSON file are each skipped whole. COPY reports them as `LOAD_FAILED`, which the flow records in `LOAD_AUDIT` as `REJECTED`.
- **JSON loading:** a JSON file loads into `raw` with all four file columns filled.
- **Reruns:** a second COPY of the same files loads nothing and reports each as `LOAD_SKIPPED`.
- **Header-only files:** a file with only its header row loads as `LOADED` with 0 rows, which is the usual flags day.
- **Mappings:** every demo user has a mapping row, and each table's row count matches the spec.
- **After the backfill:**
  - Every manifest file has a `LOADED` audit row.
  - No `_file_name` and `_file_row_number` pair repeats.
  - Each entity's row counts are within 10% of the spec's targets.
  - `PRICES_DAILY` has 101 closes on every trading day in the window, by `MARKET_HOLIDAYS`, and none on any other date.
  - Every price row's own date equals the business date in its file name.
  - No ticker has closes off a whole cent on two or more days, and no close moves more than 40% from the previous trading day (Decision 8).
  - No universe ticker has a split in the window.
  
  Before the backfill has run, these print `SKIP:`.

**`pipeline/tests/` (pytest).** No Snowflake connection or network is needed. yfinance is replaced by a stub that returns small tables in its own shape, with made-up prices (Decision 7). The tests check:

- **The holiday file:** every row is a weekday, no date repeats, each year has at least nine closures, and every early close has a close time.
- **The calendar:** a weekend or a `CLOSED` date isn't a trading day; an early close ends at 1:00 p.m. Eastern; a date in a year the file doesn't cover raises an error.
- **The fetcher:**
  - It calls yfinance with `auto_adjust=False` and `actions=True`.
  - It writes only universe tickers: one prices row per ticker for the date, and the ten-day window's dividends and splits.
  - The same table gives byte-identical files.
  - A holiday is never requested, and a trading day before its close plus two hours isn't either.
  - A missing ticker on a trading day raises a retryable error and writes no file.
  - A rate-limit error waits and retries.
  - A date whose files are already on the stage makes no request.
- **A live smoke test**, run only when asked (`pytest -m live`): one past trading day returns closes for all 101 tickers, including the four ETFs and `BRK-B`, and a dividend known to fall in the window appears.

- **Determinism:**
  - Generating a date twice gives byte-identical files.
  - A replay straight to day D matches a replay to D−1 followed by one more day.
- **Reconciliation:** each day's positions equal the previous day's plus that day's transactions, and cash never goes below zero.
- **Dividends:** an account that held a security at the end of the day before its ex-dividend date gets a `DIVIDEND` on the pay date, for quantity times the cash amount, and an account that bought on the ex-dividend date doesn't.
- **Fake values stay in their safe ranges:** tax IDs start with 9 with middle digits below 50, phone numbers are 555-0100 to 555-0199, and every email is at `example.com`.
- **Planted problems:** the counts in the files match `planted.py`, and every planted note PII value appears in its note.
- **Suspicious-activity patterns:** each pattern meets its definition, no decoy does, and every flag links only to transactions in the flagged account.
- **Manifests:** the expected row counts equal the rows actually written.

## Part F: Each source, from file to staging

Each record follows Dana Whitfield (`CL-000123`) in the Whitfield household (`HH-00045`) and the Roth IRA `8812-4471-09`, where the source covers them. Values marked *planted* are deliberate data-quality problems. The staging previews are what step 3's `STG_<SOURCE>__<ENTITY>` views will return. Staging views parse, type, clean and combine split columns, but don't join or deduplicate. Every staging view also carries `_business_date` and `_file_version`, read from the file name, along with the file columns.

Marketplace samples show the expected columns with illustrative values. Part A's probe replaces them with the real ones.

### 1. Company universe

A CSV in the repo, loaded by `dbt seed`. It has no stage file and no bronze table.

```text
# dbt/seeds/universe.csv (built 2026-12-09; source shortened here)
ticker,cik,company_name,security_type,asset_class,share_class_note,source,as_of
AAPL,0000320193,Apple Inc.,EQUITY,US_EQUITY,,"S&P 100 on 2026-09-09: Wikipedia revision 1374089400, ...",2026-09-09
GOOGL,0001652044,Alphabet Inc.,EQUITY,US_EQUITY,Class A held; Class C (GOOG) not held,"S&P 100 on 2026-09-09: ...",2026-09-09
BRK-B,0001067983,Berkshire Hathaway Inc.,EQUITY,US_EQUITY,Class B held; Class A not held,"S&P 100 on 2026-09-09: ...",2026-09-09
AGG,,iShares Core US Aggregate Bond ETF,ETF,BOND,,Benchmark and model portfolio ETF,2026-09-09
```

Yahoo writes share classes with a hyphen, as the universe does, so the same ticker works for prices. The yfinance probe confirms it (Part G). In `SILVER.UNIVERSE`, the same values are typed (`as_of` is a `DATE`). An ETF's `cik` is empty because it files no 10-K. `pipeline/src/wealth_pipeline/universe.py` reads the same file for the fetcher and checks it.

**How it was built, on 2026-12-09.** The S&P page shows only the top holdings, so the list comes from a maintained public one, checked against S&P:

- **The list:** the Wikipedia S&P 100 article as it stood at the end of 2026-09-09, revision 1374089400: 101 tickers, Alphabet's two classes included. Its table says "as of 2025-09-22" and carries an out-of-date warning, so every change recorded in its edit history since then was checked against S&P Dow Jones Indices' own announcements: UBER for CHTR (2025-09-22), MU, LRCX, AMAT and GEV for PYPL, AIG, MET and TGT (2026-03-23), BK renamed BNY (2026-05-21), and HONA for HON (2026-06-29 and 30). December 2025 had no S&P 100 change. S&P announced the September rebalance on 2026-09-04, effective 2026-09-21, so NKE, SPG and CL are still in, and DELL, PANW, ANET and SNDK aren't.
- **Not a second list.** iShares' holdings file for its S&P 100 ETF, OEF, would have been the independent check, but its site returns a page instead of the file to scripts.
- **Left out:** GOOG, because one class per company is held, and HONA, Honeywell Aerospace, a member on 2026-09-09 whose first close on Yahoo is 2026-06-15, inside the history window. That left 99 companies and the four ETFs, 103 tickers, before step 16 and Decision 8 made it 97 companies, 101 tickers.
- **BNY** has closes for the whole window on Yahoo under its new ticker, so the rename needs nothing for prices. A custodian file from before 2026-05-21 could still say `BK`, which is what the ticker aliases were for. BNY has since left the universe (build plan, step 16), and the `BK` alias with it.
- **CIKs** come from `COMPANY_INDEX`, US exchanges only: one per company. XOM's is its new holding company's (Part A, Results).

### 2. Closing prices, dividends and splits (Yahoo Finance, through landing)

Fetched by `market.py` with yfinance (Part G), landed on the batch stage, and loaded like the custodian files. Values here are illustrative.

**On the stage.** Two files per trading day.

`yahoo/prices/2026-12-07/prices_2026-12-07_v1.csv.gz` has one row per universe ticker, with the numbers exactly as yfinance returned them, float noise included:

```text
ticker,price_date,open,high,low,close,adj_close,volume
AAPL,2026-12-07,229.11000061035156,233.02000427246094,228.64999389648438,231.17999267578125,230.4199981689453,41235812
```

`yahoo/actions/2026-12-07/actions_2026-12-07_v1.csv.gz` lists every dividend, split and fund capital gain for universe tickers dated within the ten trading days through 2026-12-07, as Yahoo showed them that day. `action_type` is `DIVIDEND`, `SPLIT` or `CAPITAL_GAIN`; only funds, such as the ETFs, have capital gains. Most days it has a few dividends, and on many it has only its header row. How the ledger treats a capital gain is open: paying it like a dividend is the likely answer, decided in build step 8.

```text
ticker,action_date,action_type,value
JNJ,2026-11-24,DIVIDEND,1.3
```

yfinance returns a wide table, with one column group per ticker. The fetcher reshapes it into one row per ticker and changes nothing else.

**In bronze.** `BRONZE.YAHOO_PRICES` and `BRONZE.YAHOO_ACTIONS` hold every value as text, untagged, with the four file columns.

**In staging.** `STG_YAHOO__PRICES`:

| `ticker` | `price_date` | `_business_date` | `open` | `high` | `low` | `close` | `adj_close` | `volume` | `_file_version` |
|---|---|---|---|---|---|---|---|---|---|
| AAPL | 2026-12-07 | 2026-12-07 | 229.1100 | 233.0200 | 228.6500 | 231.1800 | 230.4200 | 41235812 | 1 |

The test that `price_date` equals `_business_date` catches a file written under the wrong date.

`STG_YAHOO__ACTIONS`, where `_business_date` is the day the action was seen:

| `ticker` | `action_date` | `action_type` | `value` | `_business_date` |
|---|---|---|---|---|
| JNJ | 2026-11-24 | DIVIDEND | 1.3000 | 2026-12-07 |

**In silver.** The daily flow appends one date to `SILVER.PRICES_DAILY`:

| `ticker` | `business_date` | `close` | `price_source` | `recorded_at` |
|---|---|---|---|---|
| AAPL | 2026-12-07 | 231.1800 | yahoo | 2026-12-08 07:01:12 -07:00 |

### 3. SEC filings (Marketplace, read in place)

```text
SEC_CORPORATE_REPORT_INDEX (from the probe)
CIK        | COMPANY_NAME | ADSH                 | FILED_DATE | FORM_TYPE | FISCAL_PERIOD | FISCAL_YEAR
0000320193 | APPLE INC    | 0000320193-25-000079 | 2025-10-31 | 10-K      | Q4            | 2025

SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES (from the probe; the text's length, not the text)
CIK        | ADSH                 | ITEM_NUMBER     | ITEM_TITLE   | PLAINTEXT_CONTENT
0000320193 | 0000320193-25-000079 | PART I, Item 1A | Risk Factors | 67,946 characters
```

With a three-month lag, a 10-K filed in late October isn't visible until about February, so "two fiscal years" means the two most recent the listing has. Silver builds `FILINGS`, and `FILING_CHUNKS` with one row per passage of about 512 tokens. That comes with the AI step.

| `cik` | `adsh` | `form_type` | `fiscal_year` | `section` | `chunk_index` | `chunk_text` |
|---|---|---|---|---|---|---|
| 0000320193 | 0000320193-25-000079 | 10-K | 2025 | `ITEM_1A` | 3 | "The Company's business depends on ..." |

### 4. CRM extract: clients, households, advisors, branches

**On the stage.**

- **Files:** one per entity, such as `crm/clients/2026-12-07/clients_2026-12-07_v1.json.gz`.
- **Contents:** the first day holds every record. Each later day holds only the records that changed.

```json
{"client_id":"CL-000123","household_id":"HH-00045","first_name":"Dana","last_name":"Whitfield","dob":"04/09/1961","tax_id":"900-12-3456","email":"dana.whitfield@example.com","phone_area_code":"212","phone_number":"555-0142","tax_filing_status":"married_joint","risk_tolerance":{"score":58,"profile":"Moderate Growth","assessed_on":"Dec 7, 2026"},"beneficiaries":[{"name":"Sam Whitfield","relationship":"child","pct":50},{"name":"Alex Whitfield","relationship":"child","pct":50}],"kyc":{"status":"verified","verified_on":"2025-11-02"},"advisor_id":"ADV-007","op":"upsert","updated_at":"2026-12-07T21:14:09Z"}
```

*Planted:* `dob` as `04/09/1961`, `assessed_on` as `Dec 7, 2026`, and the profile as `Moderate Growth`. A deleted record repeats the full last record with `"op":"delete"`.

```json
{"household_id":"HH-00045","household_name":"Whitfield Household","primary_advisor_id":"ADV-007","branch_id":"BR-01","fee_tier":"TIER_2","op":"upsert","updated_at":"2026-06-08T06:00:00Z"}
{"advisor_id":"ADV-007","first_name":"Priya","last_name":"Raman","branch_id":"BR-01","hire_date":"2014-08-18","op":"upsert","updated_at":"2026-06-08T06:00:00Z"}
{"branch_id":"BR-01","branch_name":"Cherry Creek","city":"Denver","state":"CO","op":"upsert","updated_at":"2026-06-08T06:00:00Z"}
```

**In bronze.** `BRONZE.CRM_CLIENTS`; the other three tables have the same shape.

| Column | Type | Value |
|---|---|---|
| `raw` | VARIANT, tagged `RAW_RECORD` | The JSON record above, unchanged |
| `_file_name` | VARCHAR | `crm/clients/2026-12-07/clients_2026-12-07_v1.json.gz` |
| `_file_row_number` | NUMBER | 3 |
| `_file_last_modified` | TIMESTAMP_NTZ, UTC | 2026-12-08 14:05:12 |
| `_loaded_at` | TIMESTAMP_LTZ | 2026-12-08 07:05:20.118 -07:00 |

**In staging.** `STG_CRM__CLIENTS`:

| `client_id` | `household_id` | `date_of_birth` | `tax_id` | `phone` | `risk_profile` | `risk_score` | `risk_assessed_on` | `kyc_status` | `op` | `updated_at` |
|---|---|---|---|---|---|---|---|---|---|---|
| CL-000123 | HH-00045 | 1961-04-09 | 900-12-3456 | +12125550142 | MODERATE_GROWTH | 58 | 2026-12-07 | verified | upsert | 2026-12-07 14:14:09 -07:00 |

Names, email, filing status and beneficiaries (as a `VARIANT`) also come through. The tax ID column is tagged `TAX_ID` and the date of birth `DATE_OF_BIRTH`, so masking applies from staging on. The label mapping (`Moderate Growth` to `MODERATE_GROWTH`) is a lookup in the `label_maps` seed. dbt inlines it as a `CASE` expression, so the staging view still doesn't join.

### 5. Custodian accounts

**On the stage.** `custodian/accounts/2026-06-08/accounts_2026-06-08_v1.csv.gz`, the first full file:

```text
account_number,custodian_id,household_id,client_id,account_type,opened_on,model_portfolio,status,updated_at
8812-4471-09,CUST-A,HH-00045,CL-000123,ROTH_IRA,2019-06-03,MODERATE_GROWTH,open,2026-06-08T06:00:00Z
8812-4471-12,CUST-A,hh-00045,,JOINT,2015-02-17,MODERATE_GROWTH,open,2026-06-08T06:00:00Z
```

*Planted:* `hh-00045`. A joint account has no single client, so `client_id` is empty.

**In bronze.** `BRONZE.CUSTODIAN_ACCOUNTS` stores every value as text, exactly as sent (`hh-00045`, `2019-06-03`), with the four file columns. `account_number` is tagged.

**In staging.** `STG_CUSTODIAN__ACCOUNTS`:

| `account_number` | `household_id` | `client_id` | `account_type` | `opened_on` | `status` | `updated_at` |
|---|---|---|---|---|---|---|
| 8812-4471-12 | HH-00045 | NULL | JOINT | 2015-02-17 | open | 2026-06-08 00:00:00 -06:00 |

### 6. Custodian positions

**On the stage.** `custodian/positions/2026-12-07/positions_2026-12-07_v1.csv.gz`:

```text
business_date,account_number,ticker,quantity,cost_basis_total,market_value
2026-12-07,8812-4471-09,AAPL,150,"$21,450.00","$34,677.00"
2026-12-07,8812-4471-09,CASH,3120.55,"$3,120.55","$3,120.55"
2026-12-07,8812-4471-09,MSFT,0,$0.00,$0.00
```

*Planted:* money as text from 2026-09-01, and the closed MSFT position left in the file.

**In bronze.** `BRONZE.CUSTODIAN_POSITIONS`:

| `business_date` | `account_number` | `ticker` | `quantity` | `cost_basis_total` | `market_value` | `_file_name` | `_file_row_number` |
|---|---|---|---|---|---|---|---|
| 2026-12-07 | 8812-4471-09 | AAPL | 150 | $21,450.00 | $34,677.00 | `custodian/positions/2026-12-07/positions_2026-12-07_v1.csv.gz` | 1 |

**In staging.** `STG_CUSTODIAN__POSITIONS`:

| `business_date` | `account_number` | `ticker` | `quantity` | `cost_basis_total` | `market_value` | `price` | `avg_cost_per_share` | `unrealized_gain` |
|---|---|---|---|---|---|---|---|---|
| 2026-12-07 | 8812-4471-09 | AAPL | 150 | 21450.00 | 34677.00 | 231.18 | 143.00 | 13227.00 |
| 2026-12-07 | 8812-4471-09 | MSFT | 0 | 0.00 | 0.00 | NULL | NULL | 0.00 |

Staging keeps the zero row, and the silver table drops it. The silver table also keeps the latest version, so v2 of 2026-11-20 replaces v1 (Decision 2).

### 7. Custodian transactions

**On the stage.** `custodian/transactions/2026-12-07/transactions_2026-12-07_v1.csv.gz`:

```text
transaction_id,business_date,office_code,account_no,type,ticker,quantity,price,amount,method,trade_date,trade_time
TR-20261207-000311,2026-12-07,8812,4471-09,SELL,NVDA,25,181.40,4535.00,,2026-12-07,10:03:11
TR-20261207-000312,2026-12-07,8812,4471-09,DIVIDEND, aapl,,,39.00,,2026-12-07,07:00:00
TR-20261207-000318,2026-12-07,8812,4471-09,WITHDRAWAL,,,,2500.00,ACH,2026-12-07,11:20:00
```

*Planted:* the ticker ` aapl`, and the withdrawal sent as positive. The account number in two columns and the Eastern date and time in two columns are how this source always sends them.

**In bronze.** `BRONZE.CUSTODIAN_TRANSACTIONS` holds all twelve columns as text, including the leading space in ` aapl`. `office_code` and `account_no` are tagged.

**In staging.** `STG_CUSTODIAN__TRANSACTIONS`:

| `transaction_id` | `account_number` | `type` | `ticker` | `quantity` | `price` | `amount` | `method` | `traded_at` |
|---|---|---|---|---|---|---|---|---|
| TR-20261207-000311 | 8812-4471-09 | SELL | NVDA | 25 | 181.40 | 4535.00 | NULL | 2026-12-07 08:03:11 -07:00 |
| TR-20261207-000312 | 8812-4471-09 | DIVIDEND | AAPL | NULL | NULL | 39.00 | NULL | 2026-12-07 05:00:00 -07:00 |
| TR-20261207-000318 | 8812-4471-09 | WITHDRAWAL | NULL | NULL | NULL | -2500.00 | ACH | 2026-12-07 09:20:00 -07:00 |

Staging trims and uppercases tickers and writes share classes with `-`. Mapping old tickers such as `FB` to current ones needs the date-ranged alias seed, so that's a join, done in the silver table.

### 8. Access mappings

These are local files, loaded by SECURITYADMIN through `GOVERNANCE.ACCESS.MAPPINGS_STAGE`. They don't go through landing, bronze or Prefect.

```text
user_map.csv
snowflake_user,person_type,advisor_id,associate_id,branch_id
DEMO_ADVISOR_A,advisor,ADV-007,,
DEMO_BRANCH_MANAGER,branch_manager,,,BR-01

advisor_household.csv          advisor_branch.csv      associate_advisor.csv
advisor_id,household_id,relationship   advisor_id,branch_id   associate_id,advisor_id
ADV-007,HH-00045,primary                ADV-007,BR-01          ASC-02,ADV-007
ADV-005,HH-00045,secondary
```

`GOVERNANCE.ACCESS.USER_MAP` and the other three tables hold the same rows, typed as the step 1 tables define them. Empty fields load as NULL. In this sample, `ADV-007` is Advisor A, so the Whitfield household is one of Advisor A's.

### 9. Investment policy statements

**On the stage.** `LANDING.DOCS_STAGE/ips/ips_HH-00045_2026-03-02_v1.pdf`, one or two pages. Its text, as `AI_PARSE_DOCUMENT` in layout mode should return it:

```text
# Investment Policy Statement
Whitfield Household (HH-00045)    Effective date: March 2, 2026
Clients: Dana Whitfield, Jordan Whitfield    Advisor: Priya Raman

## 1. Objective
Long-term growth with moderate income ...
## 2. Risk profile
Moderate growth ...
## 3. Target allocation
| Asset class          | Target        |
| US equity            | 50%           |
| International equity | 0.15          |
| Bonds                | thirty percent|
| Cash                 | 5%            |
## 4. Concentration limit
No single security may exceed 10% of household assets.
## 5. Restrictions
No tobacco companies.
## 6. Signatures
```

*Planted:* percentages in three forms.

**In bronze.** There's no table. The directory table records the file:

| `RELATIVE_PATH` | `SIZE` | `LAST_MODIFIED` | `MD5` |
|---|---|---|---|
| ips/ips_HH-00045_2026-03-02_v1.pdf | 41872 | 2026-12-07 07:12:44 -07:00 | 9b1c… |

**In silver.** Built in step 3: `IPS_TERMS` and `IPS_PASSAGES`.

| `household_id` | `effective_date` | `target_allocation` | `max_position_pct` | `restrictions` |
|---|---|---|---|---|
| HH-00045 | 2026-03-02 | `{"us_equity":50,"intl_equity":15,"bonds":30,"cash":5}` | 10 | `["no tobacco"]` |

| `household_id` | `doc_type` | `section` | `passage_text` |
|---|---|---|---|
| HH-00045 | ips | Restrictions | "No tobacco companies." |

Two households get a newer statement, so the rule that only the latest version is indexed has something to prove.

### 10. Notes and emails

**On the stage.** `crm/notes/2026-11-18/notes_2026-11-18_v1.json.gz`:

```json
{"note_id":"NT-004512","household_id":"HH-00045","client_id":"CL-000123","advisor_id":"ADV-007","channel":"meeting","subject":null,"created_at":"2026-11-18T15:20:00Z","body":"Met with Dana. She's worried about tariff exposure in her AAPL position and wants to talk about trimming it. She read me her SSN, 900 12 3456, to update the beneficiary form..."}
```

*Planted:* the tax ID, written `900 12 3456`.

**In bronze.** `BRONZE.CRM_NOTES` has one `raw` VARIANT, tagged `RAW_RECORD`, and the four file columns.

**In staging.** `STG_CRM__NOTES`:

| `note_id` | `household_id` | `client_id` | `advisor_id` | `channel` | `subject` | `created_at` | `body` |
|---|---|---|---|---|---|---|---|
| NT-004512 | HH-00045 | CL-000123 | ADV-007 | meeting | NULL | 2026-11-18 08:20:00 -07:00 | The original text, tagged `UNREDACTED_TEXT` |

The redacted copy is added in the silver `NOTES` table, because `AI_REDACT` runs once per row in an incremental model, not in a view.

### 11. Suspicious-activity flags

**On the stage.** Two files every business day, usually holding only their header row:

```text
compliance/flags/2026-09-15/flags_2026-09-15_v1.csv.gz
flag_id,account_number,household_id,pattern,detected_on,window_start,window_end,total_amount,status
FL-0003,5521-0937-14,HH-00071,STRUCTURING,2026-09-15,2026-09-08,2026-09-14,37600.00,OPEN

compliance/flag_transactions/2026-09-15/flag_transactions_2026-09-15_v1.csv.gz
flag_id,transaction_id
FL-0003,TR-20260908-000127
FL-0003,TR20260910000094
```

*Planted:* the second transaction ID in compact form.

**In bronze.** `BRONZE.COMPLIANCE_FLAGS` and `BRONZE.COMPLIANCE_FLAG_TRANSACTIONS` hold the values as text, exactly as sent. `AML_ONLY` hides every row from everyone but the AML officer and the transform service, from the moment the rows load.

**In staging.** `STG_COMPLIANCE__FLAG_TRANSACTIONS`:

| `flag_id` | `transaction_id` |
|---|---|
| FL-0003 | TR-20260908-000127 |
| FL-0003 | TR-20260910-000094 |

The staging views read tables that carry `AML_ONLY`, so the policy still applies to them.

### 12–13. Price ticks and trades

These come with the streaming step. Rows go straight into the typed tables `BRONZE.STREAM_TICKS` and `BRONZE.STREAM_TRADES`, in the shapes in the spec. With prices fetched each day, the simulation runs on the real calendar, so `ts` is the real time the tick was sent, as the README says.

## Part G: Market data from Yahoo Finance

### Setup

There's no sign-up and no key. One step comes first: add `pipeline/out/` to `.gitignore` before anything is fetched or generated. It will hold real prices, which the repo can't republish, and synthetic PII.

### Probe

**In two parts, so the six-month download happens once, through a finished intake.** A small probe first, to learn yfinance's real table and fit the fetcher to it. Then, in build step 5, the one six-month download for the 103 tickers goes through the fetcher, and a check script reads the files it wrote before anything is uploaded. The questions below are answered from those files.

| Question | How |
|---|---|
| ETF coverage | SPY, QQQ, EFA and AGG have closes |
| How share classes are written | `BRK-B` returns closes |
| Ticker coverage | All 101 tickers have a close on every trading day in the window, by the holiday file |
| What "close" means | Compare AAPL's and SPY's Close on one date with the official closing price the listing exchange publishes for that date. A difference of a cent or more means Close isn't the closing auction price, and the caveats say so. |
| Dividend adjustment | With `auto_adjust=False`, Close and Adj Close differ before a dividend in the window, which shows that Close isn't dividend-adjusted |
| When a day's close appears | Fetch the same day at about two hours after the close, and again at 07:00 Mountain the next morning |
| Splits in the window | The download's actions. Any universe company that split is dropped (Decision 8). |
| Dividends | For three payers, the ex-dividend dates and amounts match what the companies announced |

### Small probe, 2026-12-09

One download of AAPL, `BRK-B`, SPY and JNJ from 2026-11-16 to 2026-12-08, about four requests, kept in the scratch folder, never in the repo. A second download of AAPL and a made-up ticker showed what a failed ticker looks like.

| Question | Finding |
|---|---|
| Table shape | Column levels `Ticker` and `Price`, one group per ticker. The index is dates at midnight, with no time zone, exactly the 16 trading days in the holiday file: no row on Thanksgiving, a row on the early close. |
| Fields | Open, High, Low, Close, Adj Close, Volume, Dividends, Stock Splits. **SPY, a fund, also has Capital Gains,** which stocks don't. The fetcher records any as `CAPITAL_GAIN` actions. |
| Types | Prices are float64 with float noise, all within 0.003 cents of a whole cent. Volume is int64. |
| `BRK-B` | Returns closes under that ticker |
| Dividend adjustment | JNJ's 1.34 dividend on 2026-11-24 appears, and its Adj Close differs from Close only before that date. With `auto_adjust=False`, Close isn't dividend-adjusted. |
| A failed ticker | yfinance doesn't raise. It logs "possibly delisted; no timezone found" and returns that ticker's six price columns all empty, with no Dividends or Stock Splits. The fetcher counts it as missing and stops. |
| End to end | The fetcher, fed the saved table, wrote seven days to a scratch folder. Each prices file had four rows, JNJ's dividend appeared in every actions file whose window covers 2026-11-24, and a rerun made no request. |

### How `fetch_market` works, for one business date

1. **Only trading days are fetched.** A weekend or a `CLOSED` date in the holiday file is never requested. A date in a year the file doesn't cover raises an error (Decision 9).
2. **Only closed days are fetched.** Before two hours after the day's close, 4:00 p.m. Eastern or the early-close time, the flow waits without an error.
3. **Each date is fetched once.** If the date's two files are already on the stage or in `pipeline/out/`, nothing is requested, so a rerun uses the same files. A value Yahoo corrects later is ignored, which matches the README's rule that recorded closes never change.
4. **One download covers the ten trading days through the date,** so a dividend is seen on its ex-dividend date or up to nine trading days later, always before its pay date (Decision 3): `yf.download(tickers, start=..., end=..., interval="1d", auto_adjust=False, actions=True, repair=False, group_by="ticker", progress=False)`. `repair=False` keeps the file as Yahoo sent it. The 40% test catches bad values in silver (Decision 8).
5. **Only full days land, in date order.** A day is full when every universe ticker has a close and a volume above zero. A ticker Yahoo returns empty, or a placeholder bar with no trading, makes the day incomplete. The fetch writes the full days before the first incomplete one, then raises a retryable error naming the day and the missing tickers, so no day is ever written with a ticker missing. Writing a partial day would record it as fetched, and it would never be fetched again. A rate limit raises the same error. The flow passes the first history date through the business date, and delivered days cost nothing, so each retry and each later run picks up at the first day not yet delivered. After eight retries, 30 minutes apart, the flow fails and the date waits for a person.
6. **Two files are written:**
   - **The prices file** holds the date's closes only.
   - **The actions file** holds every dividend, split and fund capital gain in the ten-day window, header-only if there are none, so a missing file is never mistaken for a day without events.
   - **Both are written the way the generators write theirs:** sorted, gzip with a fixed header, numbers written in full so nothing is rounded, and `_v1` in the name. The manifest records each file's row count for the load audit.

**The backfill** makes one download for the 126 days plus the nine trading days before them, which fill the first date's window, then writes it out by date: a prices file and an actions file for each date. Everything in it was already published, so every dividend counts as seen on its ex-dividend date.

**Each day** costs one download, about 101 requests.

## Docs to update once the decisions are made

- **README, closing prices (Decision 1).** Prices are no longer read in place. Every place that says so changes:
  - **Overview, the data table:** public research is real. Filings are read in place from the Marketplace, and closing prices and dividends come from Yahoo Finance through the landing layer. "Every valuation uses real closing prices" still holds.
  - **Data sources, Sources table:** the Market prices row's source becomes Yahoo Finance, through yfinance, and it gains dividends. The Security master's source is the Marketplace and the universe seed.
  - **Sources and landing:** add a market data row, and say why market data goes through landing in "Why the paths differ".
  - **How files get loaded, and Streaming:** step 1 of the flow fetches and loads the closes instead of recording them from the Marketplace. The streaming producer stops at an early close.
  - **Bronze, Tables:** add `YAHOO_PRICES` and `YAHOO_ACTIONS`.
  - **Architecture decisions, Ingestion:** the "Marketplace data" row covers filings only. Add a "Closing prices" row: yfinance through Prefect, compared with a licensed API, a paid listing, a simulation offset, and an external access integration, which trial accounts don't offer.
  - **Architecture decisions:** add the holiday file (Decision 9).
- **README, Caveats:**
  - **Data sources:** prices come from an unofficial library over Yahoo Finance, for personal use. A firm would license them, and the repo holds no price data.
  - **Simplifications:** dividends are real, but their pay dates are set to the tenth trading day after the ex-dividend date (Decision 3). Yahoo's Close is split-adjusted, and a split stops the flow (Decision 8). Add what Close means if the probe shows it isn't the closing auction price.
  - **Assumptions to confirm:** remove the free listing's ETF coverage, split adjustment and next-morning publishing. Add that Yahoo has a day's closes by 07:00 Mountain the next morning, and that yfinance keeps working. If it stops, the fetch fails, and Massive's free plan is the fallback (Decision 7).
- **README, Load audit:** correct the claim that the audit doesn't reveal flag days (Decision 5).
- **README, Getting started:** add step 2: the listing, `run_step2.sh`, the Prefect server and `first_run`.
- **README, dates (Decision 1):** the Dates caveat is written (2026-12-09). Still to change: the Company universe's "as published in December 2026" and the Scale caveat's copy of it, the survivorship paragraph's "two years", and the streaming producer's default business date, which becomes the demo's today.
- **README, the universe:** 97 companies, not 100, as of 2026-09-09, with HONA left out and why, and BKNG and FDX dropped for a split; 101 securities in Streaming's tick rate; and the filing-coverage gaps for 14 companies, once the filings step decides what to do about them.
- **Spec:**
  - Every date moves back 13 weeks, picked by hand so none lands on a holiday (Decision 1).
  - §2–3: closes come from Yahoo Finance with the columns in Part F, and the volume is 126 trading days, not the two years it says now. Nothing needs prices older than the six months of history.
  - Add the actions file (dividends, splits and fund capital gains) and the holiday seed as sources.
  - Add when v2 of the restated file arrives (Decision 2).
  - Add the `{{PII}}` approach to notes (Decision 6).
  - Replace the Marketplace filing expectations with the real columns from the probe.

## Sources checked

- [Snowflake Curated Data (Free) listing](https://app.snowflake.com/marketplace/listing/GZTSZ290BV255/snowflake-curated-data-products-snowflake-curated-data-free): the one-quarter lag.
- [CREATE DATABASE](https://docs.snowflake.com/en/sql-reference/sql/create-database): `IMPORT LISTING` is required to create a database from a listing.
- [Consumer listing SQL examples](https://docs.snowflake.com/en/collaboration/consumer-listings-progaccess-examples)
- [Snowflake data docs: Stocks](https://data-docs.snowflake.com/sources/stocks) and [SEC](https://data-docs.snowflake.com/sources/sec)
- [Financial services asset management guide](https://www.snowflake.com/en/developers/guides/financial-services-asset-management/)
- [Cortex Search overview](https://docs.snowflake.com/en/user-guide/snowflake-cortex/cortex-search/cortex-search-overview): about 512 tokens per passage.
- [Trial accounts](https://docs.snowflake.com/en/user-guide/admin-trial-account): external network access is "not available for trial accounts", and adding a credit card enables AI features without upgrading the trial. Checked 2026-12-09.
- [NYSE Group 2026, 2027 and 2028 holiday and early closings calendar](https://ir.theice.com/press/news-details/2025/NYSE-Group-Announces-2026-2027-and-2028-Holiday-and-Early-Closings-Calendar/default.aspx), released 2025-12-23: the rows in `dbt/seeds/market_holidays.csv`.
- [yfinance on GitHub](https://github.com/ranaroussi/yfinance): not affiliated with Yahoo; for research and education; Yahoo's data is for personal use.
- [yfinance rate-limit discussion](https://github.com/ranaroussi/yfinance/discussions/2431): Yahoo publishes no limits and throttles by IP address.
- [yfinance on PyPI mirror](https://simple-repository.app.cern.ch/project/yfinance): release 1.3.0 (April 2026) depends on `curl_cffi`.
- [What auto_adjust=True changed](https://softhints.com/understanding-yfinance-auto_adjust-true-what-changed-and-how-to-fix-it): `download()` adjusts prices by default since about 0.2.51, and Close is split-adjusted even with `auto_adjust=False`.
- The fallback, Massive's free plan: [grouped daily](https://massive.com/docs/rest/stocks/aggregates/daily-market-summary), [dividends](https://massive.com/docs/rest/stocks/corporate-actions/dividends), [splits](https://massive.com/docs/rest/stocks/corporate-actions/splits) and its [terms](https://massive.com/legal/individuals-terms-of-service), which allow personal, non-commercial use.
