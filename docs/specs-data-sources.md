# Data sources specification

This is the field-level companion to [Data sources and caveats](../README.md#data-sources-and-caveats) and [Sources and landing](../README.md#sources-and-landing) in the README. It defines what each source is, what its records look like, how much of it there is, and which data-quality problems are planted in it for the dbt tests to catch.

Volumes are targets: the step 2 test checks each within 10% once the history is loaded. Dates follow the demo's calendar, which runs about three months behind the real one (design plan, Decision 1). Prices and amounts in the samples are illustrative.

## Conventions

**Fake values.** Every personal value comes from a range set aside for fiction or never issued:

| Value | Format | Why it's safe |
|---|---|---|
| Tax ID | `9XX-YY-ZZZZ`, with `YY` below 50 | Social Security numbers never start with 9, and the middle digits stay outside the ranges the IRS uses for ITINs |
| Phone | Any area code, then `555-0100` to `555-0199` | Reserved for fictional use |
| Email | `firstname.lastname@example.com` | `example.com` is reserved for documentation |
| Names and addresses | Faker | Not tied to any real person |

**Identifiers.**

| Entity | Format | Example |
|---|---|---|
| Branch | `BR-NN` | `BR-01` |
| Advisor | `ADV-NNN` | `ADV-007` |
| Associate | `ASC-NN` | `ASC-02` |
| Household | `HH-NNNNN` | `HH-00045` |
| Client | `CL-NNNNNN` | `CL-000123` |
| Account | `NNNN-NNNN-NN` | `8812-4471-09` |
| Transaction or trade | `TR-YYYYMMDD-NNNNNN` | `TR-20260908-000311` |
| Note or email | `NT-NNNNNN`, `EM-NNNNNN` | `NT-004512` |
| Suspicious-activity flag | `FL-NNNN` | `FL-0003` |
| Price tick | `<ticker>-<YYYYMMDD>-<HHMMSS>-<seq>` | `AAPL-20260908-143000-0007` |

A streamed trade and the custodian transaction that later confirms it share one ID.

**Types and time.**

- Source files send timestamps in UTC, in ISO 8601 (`2026-09-08T14:03:11Z`). The one exception is the custodian's trade time, which is US Eastern. Silver converts every timestamp to US Mountain Time (`America/Denver`) and keeps each value's UTC offset.
- A business date is a NYSE trading day, written `YYYY-MM-DD`.
- Money is US dollars with two decimals. Prices carry up to four decimals. Silver stores both as `NUMBER`, never `FLOAT`.
- Equity and ETF quantities are whole shares. Cash is a position with ticker `CASH`, where the quantity is the dollar balance.
- Transaction amounts are signed from the account's point of view: positive is cash in, negative is cash out.
- Sources never omit a value that applies to a record. A field that doesn't apply, such as the ticker on a deposit, is empty. The values that are present can be badly formatted or wrong (see [Planted data-quality problems](#planted-data-quality-problems)).

**Files.**

- Names follow `<entity>_<business_date>_v<n>.<ext>.gz`, such as `positions_2026-09-08_v1.csv.gz`. A correction is a new version, never an overwrite.
- Folders follow `<source>/<entity>/<business_date>/` on `LANDING.BATCH_STAGE`.
- CSV is UTF-8 with a header row, comma-delimited, and double quotes around text that needs them. JSON is one record per line.
- Every bronze row also records its file name, file version, business date and load time.

## Scale

| Item | Target |
|---|---|
| Branches | 2 |
| Advisors | 8, four per branch |
| Client service associates | 3, each supporting two or three advisors |
| Households | About 110 |
| Clients | About 200 |
| Accounts | About 350 |
| Holdings per account | About 15, plus cash |
| History | 126 trading days, from 2026-03-09 to 2026-09-04 |
| Daily runs | From 2026-09-08, the day after Labor Day, through the demo's today: the latest date in the Marketplace listing |

## Source catalog

| # | Source | Stands in for | Produced by | Format and grain | History | Ongoing | Lands in |
|---|---|---|---|---|---|---|---|
| 1 | Company universe | A published index list | Saved CSV, loaded as a dbt seed | One row per security | 97 companies and 4 ETFs | Static | `SILVER` |
| 2 | SEC filings | (real) | Marketplace | Filing index, and text by item | The two latest 10-Ks the listing holds for the 97 companies | Provider's schedule | Read in place |
| 3 | Closing prices and corporate actions | (real) | Yahoo Finance, through yfinance, run by Prefect | Two CSVs a day: one row per ticker, and the recent dividends, splits and fund capital gains | 126 trading days for 101 tickers | Daily | `BRONZE`, then `PRICES_DAILY` in `SILVER` |
| 4 | CRM extract | A CRM such as Salesforce Financial Services Cloud | Python (Faker) | JSON lines, one record per client, household, advisor or branch | About 330 records | A few changes a day | `BRONZE` |
| 5 | Custodian accounts | A custodian's account file | Python | CSV, one row per account | About 350 | Occasional opens and closes | `BRONZE` |
| 6 | Custodian positions | A custodian's position file | Python | CSV, one row per account, security and day | About 700,000 rows | About 5,600 rows a day | `BRONZE` |
| 7 | Custodian transactions | A custodian's activity file | Python | CSV, one row per transaction | About 18,900 | About 150 a day | `BRONZE` |
| 8 | Access mappings | CRM and HR assignments | Python | CSV | About 150 rows | Once, at setup | `GOVERNANCE` |
| 9 | Investment policy statements | Signed client documents | Python template rendered to PDF | One PDF of one or two pages per statement | 25 households, two with a newer statement: 27 PDFs | None | Stay on `LANDING.DOCS_STAGE` |
| 10 | Notes and emails | CRM activity | `AI_COMPLETE`, run by Prefect | JSON lines, one record per note or email | About 1,100 | About 5 a day | `BRONZE` |
| 11 | Suspicious-activity flags | A compliance monitoring system | Python | Two CSVs: flags, and flag-to-transaction links | About 7 flags | One file every business day, usually empty | `BRONZE`, then an AML-only table in `SILVER` |
| 12 | Price ticks | A market data feed | Python producer | Streamed rows | None. History is end-of-day prices only, built on the first run from source 3. | About 1,240 a minute during the demo | `BRONZE` |
| 13 | Trades | An order management system | Python producer | Streamed rows | None | A few a minute during the demo | `BRONZE` |
| 14 | Call transcripts | A call recording system | `AI_COMPLETE`, run by Prefect | JSON lines, one record per call | About 270 | About 1 a day | `BRONZE` |

Transactions break down roughly as 11,000 dividends, 4,700 buys and sells, 1,600 deposits and withdrawals, 740 quarterly fee debits, and 2,200 monthly interest payments on cash. Dividends lead because every account holds the four ETFs, and AGG pays monthly. These are estimates from the replay on made-up prices with each holding's dividends counted from its payment schedule; `wealth replay-check` gives the real count once the price history is loaded, and this table takes that number.

## Sources

### 1. Company universe

`seeds/universe.csv`, version-controlled in the repo: the S&P 100 as it stood on 2026-09-09, with one class per company, so GOOG is left out. So is HONA, Honeywell Aerospace, whose first close falls inside the history window. Fourteen members whose filing text lacks risk factors or MD&A as separate items are replaced by the next fourteen largest S&P 500 companies on 2026-09-09 whose filings have both, as `snowflake/tests/probe_universe.sql` ranks them, and whose Yahoo prices pass the checks. Booking and FedEx are left out with no replacement, because Yahoo shows a split for each inside the history window (design plan, Decision 8). That leaves 97 companies and the four ETFs, 101 tickers (design plan, Part F, 1).

| Field | Type | Notes |
|---|---|---|
| `ticker` | text | Exchange ticker, with a hyphen for share classes (`BRK-B`) |
| `cik` | text | SEC company ID, zero-padded to 10 digits. Joins holdings to filings. |
| `company_name` | text | |
| `security_type` | text | `EQUITY` or `ETF` |
| `asset_class` | text | `US_EQUITY`, `INTL_EQUITY`, `BOND` |
| `sector` | text | A company's GICS sector, as Wikipedia's S&P 500 list published it at revision 1373104626, the same revision the replacements came from. Empty for an ETF. |
| `share_class_note` | text | Set when a company has more than one listed class. Only one class is held. |
| `source` | text | The published list the row came from |
| `as_of` | date | The list's publication date |

The four ETFs are SPY (US large companies), QQQ (Nasdaq 100), EFA (developed markets outside North America) and AGG (US investment-grade bonds). They play two parts. They're the benchmarks, and they also hold the bond and international slices of the model portfolios, because the 97 companies are all US stocks. ETFs file no 10-Ks, so an ETF holding has prices but no filing text.

**Ticker aliases.** `seeds/ticker_aliases.csv` maps old tickers to current ones, with the dates each mapping applies. Silver uses the mapping in effect on each transaction's trade date, because exchanges reassign retired tickers to other companies.

| Field | Type | Notes |
|---|---|---|
| `old_ticker` | text | The ticker a source might still send |
| `new_ticker` | text | The current ticker in the universe |
| `valid_from` | date | First date the mapping applies |
| `valid_to` | date | Last date it applies. Empty while it still does. |

```text
old_ticker,new_ticker,valid_from,valid_to
FB,META,2022-06-09,
```

**Market holidays.** `seeds/market_holidays.csv` lists every NYSE full-day closure and early close from 2026 to 2028, from the exchange's published calendar. The fetcher, the generators and dbt all read it, so they agree on which days are trading days and when an early close ends.

| Field | Type | Notes |
|---|---|---|
| `market_date` | date | |
| `status` | text | `CLOSED` or `EARLY_CLOSE` |
| `close_time_et` | text | `13:00` on an early close. Empty otherwise. |
| `name` | text | The holiday, such as `Independence Day` |
| `source` | text | The exchange release the row came from |

### 2. SEC filings (Marketplace)

Read in place from Snowflake Public Data (Free), mounted as `SNOWFLAKE_CURATED_DATA_FREE.PUBLIC_DATA_FREE`, which runs about a quarter behind. The columns silver reads, from the probe on 2026-12-09 (design plan, Part A):

- **`SEC_CORPORATE_REPORT_INDEX`,** one row per filing: `CIK`, `COMPANY_NAME`, `ADSH` (the accession number), `FILED_DATE`, `FORM_TYPE`, `FISCAL_PERIOD`, `FISCAL_YEAR`.
- **`SEC_CORPORATE_REPORT_ITEM_ATTRIBUTES`,** one row per item of a filing: the same keys, `ITEM_NUMBER` (such as `PART I, Item 1A`), `ITEM_TITLE`, and the text as `PLAINTEXT_CONTENT` and `HTML_CONTENT`.
- **`COMPANY_INDEX`,** which gives each ticker's CIK: `COMPANY_ID`, `COMPANY_NAME`, `CIK`, `PRIMARY_TICKER`, `PRIMARY_EXCHANGE_CODE`.

"Two fiscal years" means the two latest 10-Ks the listing holds. For every company in the universe, both have risk factors (Item 1A) and MD&A (Item 7) longer than 5,000 characters. That's by construction: the fourteen S&P 100 members whose filings put those sections in an exhibit, had only one 10-K in the item table, or, for ExxonMobil, sat under an old CIK were replaced (source 1). Fundamentals haven't been probed yet.

The filings are declared as dbt sources with freshness checks, so a provider delay is reported like a late file.

### 3. Closing prices and corporate actions (Yahoo Finance)

Fetched with yfinance by the daily flow, landed on `LANDING.BATCH_STAGE` and loaded into bronze like the custodian files. Two CSVs a trading day, under `yahoo/`, with every value as yfinance returned it:

```text
prices_2026-09-08_v1.csv.gz
ticker,price_date,open,high,low,close,adj_close,volume
AAPL,2026-09-08,229.11000061035156,233.02000427246094,228.64999389648438,231.17999267578125,230.4199981689453,41235812

actions_2026-09-08_v1.csv.gz
ticker,action_date,action_type,value
JNJ,2026-08-25,DIVIDEND,1.3
```

- **Prices** have one row per universe ticker. `close` is adjusted for splits but not for dividends. Staging rounds it to the cent, because Yahoo now and then sends a half-cent last trade.
- **Actions** list every dividend, split and fund capital gain dated within the ten trading days through the business date, as Yahoo showed them that day. On a day with none, the file has only its header.
- **`PRICES_DAILY`** records a date's closes once all 101 are loaded, and never changes them.
- **Dividends** are real, but each is paid on the tenth trading day after its ex-dividend date, because Yahoo doesn't give pay dates (design plan, Decision 3). A fund's capital gain is paid the same way.
- **A split** in the universe stops the flow, because the custodian files would need the share counts adjusted (design plan, Decision 8).

### 4. CRM extract

JSON lines under `crm/<entity>/<business_date>/`, one file per entity: `clients`, `households`, `advisors`, `branches`. The first file holds every record. Later files hold only records that changed, each marked `upsert` or `delete`. Nested fields show `VARIANT` handling in bronze. Bronze keeps every file, so silver builds each record's history from them.

```json
{"client_id":"CL-000123","household_id":"HH-00045","first_name":"Dana","last_name":"Whitfield",
 "dob":"1961-04-09","tax_id":"900-12-3456","email":"dana.whitfield@example.com","phone_area_code":"212","phone_number":"555-0142",
 "tax_filing_status":"married_joint",
 "risk_tolerance":{"score":62,"profile":"MODERATE_GROWTH","assessed_on":"2026-03-02"},
 "beneficiaries":[{"name":"Sam Whitfield","relationship":"child","pct":50}],
 "kyc":{"status":"verified","verified_on":"2025-11-02"},
 "advisor_id":"ADV-007","op":"upsert","updated_at":"2026-03-09T06:00:00Z"}
```

- **Risk profiles:** `CONSERVATIVE`, `MODERATE`, `MODERATE_GROWTH`, `GROWTH`, `AGGRESSIVE`. Each maps to a model portfolio.
- **KYC status:** `verified`, `pending`, `expired`.
- **Households** carry a name, primary advisor, branch and the household's fee breakpoint tier.
- **Advisors** carry a name, branch and hire date. **Branches** carry a name and city.

The CRM holds no AML data. Suspicious-activity flags come from their own system (source 11).

### 5. Custodian accounts

`custodian/accounts/<business_date>/accounts_<business_date>_v<n>.csv.gz`. The first file holds every account. Later files hold opens, closes and changes.

```text
account_number,custodian_id,household_id,client_id,account_type,opened_on,model_portfolio,status,updated_at
8812-4471-09,CUST-A,HH-00045,CL-000123,ROTH_IRA,2019-06-03,MODERATE_GROWTH,open,2026-03-09T06:00:00Z
```

- **Account types:** `TAXABLE`, `IRA`, `ROTH_IRA`, `JOINT`, `TRUST`. A joint or trust account has a household but no single client, so `client_id` is empty.
- **Status:** `open`, `closed`.

### 6. Custodian positions

`custodian/positions/<business_date>/positions_<business_date>_v<n>.csv.gz`. A full snapshot of every open account's holdings at the close of the business date.

```text
business_date,account_number,ticker,quantity,cost_basis_total,market_value
2026-09-08,8812-4471-09,AAPL,150,"$21,450.00","$34,677.00"
2026-09-08,8812-4471-09,AGG,220,"$21,340.00","$21,868.00"
2026-09-08,8812-4471-09,CASH,3120.55,"$3,120.55","$3,120.55"
```

Files before 2026-06-02 send money as plain numbers, such as `34677.00`. From that date the custodian's export formats it as text, one of the planted problems.

**Market value** is quantity times that day's real close for the ticker, from `PRICES_DAILY`, rounded to the cent. The file carries no price column. Silver derives it:

| Derived field | Formula | Example (AAPL row) |
|---|---|---|
| `price` | `market_value / NULLIF(quantity, 0)` | 34,677.00 / 150 = 231.18 |
| `avg_cost_per_share` | `cost_basis_total / NULLIF(quantity, 0)` | 21,450.00 / 150 = 143.00 |
| `unrealized_gain` | `market_value - cost_basis_total` | 13,227.00 |

`NULLIF` makes a zero quantity return null. Snowflake's `DIV0NULL` would return 0 instead, which reads as a $0 price. Cash always derives a price of 1.00.

The derived price is a reconciliation check, not a second price source. End-of-day valuations and returns read `PRICES_DAILY`. A real firm runs the same check against its custodian's prices, and calls a disagreement a price break.

A day's positions follow from the prior day's positions plus that day's transactions, including any trades streamed that day, so the reconciliation test holds. Holdings on 2026-03-09 are the starting point.

### 7. Custodian transactions

`custodian/transactions/<business_date>/transactions_<business_date>_v<n>.csv.gz`. Every transaction that settled in the account on the business date.

```text
transaction_id,business_date,office_code,account_no,type,ticker,quantity,price,amount,method,trade_date,trade_time
TR-20260908-000311,2026-09-08,8812,4471-09,SELL,NVDA,25,181.40,4535.00,,2026-09-08,10:03:11
TR-20260908-000312,2026-09-08,8812,4471-09,DIVIDEND,AAPL,,,39.00,,2026-09-08,07:00:00
TR-20260908-000313,2026-09-08,5521,0937-14,DEPOSIT,,,,9400.00,MONEY_ORDER,2026-09-08,10:41:00
```

| Field | Notes |
|---|---|
| `office_code`, `account_no` | The account number in two parts, as the custodian's activity file sends it. Silver joins them. |
| `type` | `BUY`, `SELL`, `DIVIDEND`, `INTEREST`, `DEPOSIT`, `WITHDRAWAL`, `FEE` |
| `ticker`, `quantity`, `price` | Set for buys, sells and dividends (ticker only). Empty otherwise. |
| `price` | The execution price. A streamed trade keeps its tick price. Every other trade executes at that day's close. |
| `amount` | Signed. A buy, withdrawal or fee is negative, but a few arrive with the wrong sign. |
| `method` | For deposits and withdrawals only: `ACH`, `WIRE`, `CHECK`, `MONEY_ORDER` |
| `trade_date`, `trade_time` | When the transaction happened, in two columns, in US Eastern time. Silver combines them into one Mountain Time timestamp. |

A buy or sell that was streamed during the day appears here the next day with the same ID. Silver keeps one row, and the custodian's version is the record.

### 8. Access mappings

Four small CSVs, uploaded to a stage in `GOVERNANCE` and loaded once by SECURITYADMIN, outside Prefect.

| File | Columns | Rows |
|---|---|---|
| `user_map.csv` | `snowflake_user, person_type, advisor_id, associate_id, branch_id` | One per demo user |
| `advisor_household.csv` | `advisor_id, household_id, relationship` (`primary` or `secondary`) | About 135: every household has a primary advisor, and about 25 have a secondary one |
| `advisor_branch.csv` | `advisor_id, branch_id` | 8 |
| `associate_advisor.csv` | `associate_id, advisor_id` | About 7 |

`person_type` is `advisor`, `associate`, `branch_manager`, `compliance` or `aml_officer`. The row access policies look up `CURRENT_USER()` in `user_map`, then follow the other three tables. Demo users are `DEMO_ADVISOR_A`, `DEMO_ADVISOR_B`, `DEMO_BRANCH_MANAGER`, `DEMO_COMPLIANCE` and `DEMO_AML_OFFICER`. Only two of the eight advisors have Snowflake users, Advisor A and Advisor B, both in `BR-01`. The other six exist only as data.

### 9. Investment policy statements

PDFs on `LANDING.DOCS_STAGE`, under `ips/`, named `ips_<household_id>_<effective_date>_v<n>.pdf`.

Each statement has the household and client names, an effective date, an objective, a risk profile, a target allocation table (US equity, international equity, bonds, cash), a maximum single-position size, restrictions such as "no tobacco", and a signature block.

`AI_EXTRACT` pulls these fields into silver:

| Field | Example |
|---|---|
| `household_id` | `HH-00045` |
| `effective_date` | `2026-03-02` |
| `objective` | Long-term growth with moderate income |
| `target_allocation` | `{"us_equity":50,"intl_equity":15,"bonds":30,"cash":5}` |
| `max_position_pct` | 10 |
| `restrictions` | `["no tobacco"]` |

The template gives each section its own heading. `AI_PARSE_DOCUMENT` in layout mode keeps those headings, so silver splits each statement into one passage per section, redacts it, and the client documents search indexes it. Only the latest version of each household's statement is indexed.

The 25 households with a statement are about a quarter of the total. Two of them get a newer statement partway through the history, with a different position limit, so the search has to pick the latest. The rest fall back to a firm-wide limit of 10% for a single position, and every alert records which limit applied.

### 10. Notes and emails

JSON lines under `crm/notes/<business_date>/`, written by `AI_COMPLETE` from each household's synthetic profile and recent events, such as a sharp drop in a holding.

```json
{"note_id":"NT-004512","household_id":"HH-00045","client_id":"CL-000123","advisor_id":"ADV-007",
 "channel":"meeting","subject":null,"created_at":"2026-08-19T15:20:00Z",
 "body":"Met with Dana. She's worried about tariff exposure in her AAPL position and wants to talk about trimming it. She read me her SSN, 900-12-3456, to update the beneficiary form..."}
```

- **Channels:** `meeting`, `phone`, `email_in`, `email_out`. Emails have a subject.
- **Mix:** about 650 notes and 450 emails over the history, about 10 per household.
- **Planted PII:** about one in ten bodies includes a tax ID, account number, phone number or date of birth, written in several formats, so redaction has something to catch.
- **How the PII gets in:** the model never sees a personal value. For a note that gets one, the prompt asks for the placeholder `{{PII}}` where it belongs, and the generator puts the value in afterwards. If the model leaves the placeholder out, the value goes in a sentence added at the end. So every planted value, and its format, is known exactly, for the redaction test (design plan, Decision 6).

This source and call transcripts (14) are the two that aren't deterministic: a model writes the text, so regenerating a date gives different words. The flow therefore checks the stage first and doesn't generate a date that already has a file.

### 11. Suspicious-activity flags

Two CSVs from a stand-in compliance monitoring system, under `compliance/`:

```text
flags_2026-06-16_v1.csv
flag_id,account_number,household_id,pattern,detected_on,window_start,window_end,total_amount,status
FL-0003,5521-0937-14,HH-00071,STRUCTURING,2026-06-16,2026-06-09,2026-06-15,37600.00,OPEN

flag_transactions_2026-06-16_v1.csv
flag_id,transaction_id
FL-0003,TR-20260609-000127
FL-0003,TR-20260611-000094
FL-0003,TR-20260612-000102
FL-0003,TR-20260615-000088
```

The generator plants each pattern in the transaction history first, then writes the flag that points at those transactions. The flag arrives the business day after the last transaction in the pattern.

The extract arrives every business day, and most days it's empty. If files arrived only on days with a flag, the file names would show when a flag was raised. The load audit's row counts still show it, so only roles that can already read flags can read the audit (design plan, Decision 5).

| Pattern | Planted transactions | Flags |
|---|---|---|
| `STRUCTURING` | Three or more `MONEY_ORDER` deposits into one account, each between $9,000 and $9,900, within five business days | About 4 |
| `RAPID_MOVEMENT` | A `WIRE` deposit of at least $150,000, then a `WIRE` withdrawal of at least 90% of it within three business days, with no trades in between | About 3 |
| Decoy, not flagged | A large wire deposit that's invested within the week | About 2 |

The decoys show that a flag isn't just "a large deposit". At least one flagged household belongs to Advisor A, so the demo can show that the advisor, the advisor's agent sessions and compliance can't see the flag while the AML officer can, and that the transactions themselves stay visible to the advisor, as they would at a real firm.

**Status:** `OPEN` or `CLOSED`. There's no case management.

### 12. Price ticks

Streamed rows, written to bronze by Snowpipe Streaming:

```json
{"tick_id":"AAPL-20260908-143000-0007","ticker":"AAPL","ts":"2026-09-08T14:30:00.250Z","price":229.62,"prev_close":229.40,"scenario":"none"}
```

`prev_close` is the close the day's walk started from, normally the previous trading day's, and the drop alert measures against it. `scenario` names the scripted drop a tick belongs to, or `none`. Ticks exist only for days the stream runs. The six months of history are end-of-day prices only (see [Streaming](../README.md#streaming)).

### 13. Trades

```json
{"trade_id":"TR-20260908-000311","account_number":"8812-4471-09","ticker":"NVDA","side":"SELL","quantity":25,"price":181.40,"ts":"2026-09-08T14:03:11Z","status":"FILLED"}
```

The price is the latest tick price for the security when the trade is sent. The custodian files for the trade's business date include it with the same ID.

### 14. Call transcripts

JSON lines under `phone/calls/<business_date>/`, one record per recorded client call, from the firm's call recording system. `AI_COMPLETE` writes each transcript from the household's synthetic profile and recent events, like the notes, with the same model. Each call links to the client on the line and the household's assigned (primary) advisor, so silver can join a transcript to its client, household and advisor, and the advisor's row filter applies to it.

```json
{"call_id":"CA-000264","household_id":"HH-00045","client_id":"CL-000123","advisor_id":"ADV-007",
 "direction":"outbound","started_at":"2026-09-02T18:49:40Z","duration_seconds":767,
 "transcript":"Advisor: Hi Dana, it's Priya Raman. Before we start, can you confirm your date of birth?\nClient: Sure, it's April 9, 1961.\nAdvisor: Thanks. I wanted to talk about Apple...\nClient: I know it's a big piece of the Roth, but I don't want to sell it all..."}
```

| Field | Notes |
|---|---|
| `call_id` | `CA-` and six digits, in order from the first history date |
| `advisor_id` | The household's primary advisor, who takes and makes its calls |
| `direction` | `inbound` (the client called) or `outbound`, about 55 to 45 |
| `started_at` | UTC, during the business day |
| `duration_seconds` | 4 to 25 minutes |
| `transcript` | 10 to 20 lines, each starting `Advisor:` or `Client:`, separated by newlines |

- **Volume:** about two calls a business day over the history, about 270 in all across about 100 households, then about one a day. The first call on 2026-09-02 is always Dana Whitfield's, with her advisor, so the demo can ask what she said about her Apple position.
- **Planted PII:** about three calls in ten open with the advisor checking who's on the line, and the client gives a tax ID, account number, phone number or date of birth, in one of several formats. The model writes the placeholder `{{PII}}` and the generator puts the value in, as for the notes. If the model leaves it out, the transcript opens with two lines that carry the value.
- **Why a separate source:** a firm's call recordings live in their own system, with their own retention rules, not in the CRM. A transcript is the client's own words, where a note is the advisor's summary. Both are searchable together in the AI layer.

## Keys and deduplication

| Source | Key in silver | When the key repeats |
|---|---|---|
| CRM records | `client_id`, `household_id`, `advisor_id`, `branch_id` | The latest `updated_at` wins. The history tables keep earlier versions. |
| Accounts | `account_number` | The latest file version, then the latest `updated_at` |
| Positions | `business_date`, `account_number`, `ticker` | The latest file version |
| Transactions | `transaction_id` | The latest file version |
| Trades | `trade_id`, shared with transactions | The custodian transaction wins over the streamed trade |
| Price ticks | `tick_id` | One row |
| Notes and emails | `note_id` | One row |
| Call transcripts | `call_id` | One row |
| Investment policy statements | `household_id`, `effective_date` | The latest file version |
| Flags | `flag_id`; links on `flag_id`, `transaction_id` | The latest file version |
| Mappings | Each file's full row | SECURITYADMIN replaces the table |

## Planted data-quality problems

Sources never send a missing value. Every planted problem is a value that's formatted inconsistently or plainly wrong, or a value split across two columns, and silver repairs each one with a rule. A dbt test on the clean model then proves the problem is gone. Every one of those tests is set to error, so if a value gets past the rules, gold doesn't build and keeps its last good data.

| Planted problem | Where | Example in bronze | Silver's rule | Test on the clean model |
|---|---|---|---|---|
| Dates in several formats | CRM | `2026-09-08`, `09/08/2026`, `Sep 8, 2026` | Try each known format in turn. The CRM always writes the month before the day, so no date is ambiguous. | `not_null` |
| Money as formatted text | Positions, from 2026-06-02, when the custodian changed its export | `$34,677.00` | Strip the dollar sign and separators | `not_null`; derived price within a cent of that day's close |
| A wrong sign | Transactions | A withdrawal sent as `2500.00` | Set the sign from the transaction type | Positions reconcile with transactions |
| Ticker variants | Transactions, trades | `" aapl"`, `BRK.B`, `brk/b`, `FB` | Trim, uppercase, use `-` for share classes, then map old tickers to current ones through a seed with effective dates, using the mapping in effect on the trade date | `relationships` to the universe |
| Household ID variants | Accounts | `HH45`, `hh-00045` | Rebuild the standard form, `HH-00045` | `relationships` to households |
| Risk profile label variants | CRM | `Moderate Growth`, `moderate-growth`, `MOD_GROWTH` | Map each label to one code through a seed | `accepted_values` |
| Transaction IDs in compact form | Flag links | `TR20260609000127` | Restore the dashes | `relationships` to transactions, plus a custom test that the transaction is in the flagged account |
| Percentages in several forms | Policy statements | `50%`, `0.50`, `fifty percent` | Convert to a number from 0 to 100 | Allocation totals 100 |
| Trade date and local time in two columns | Transactions | `2026-09-08` and `10:03:11`, Eastern time | Combine them and convert to Mountain Time | `not_null`, plus a unit test across a daylight-saving change |
| Account number in two columns | Transactions | `8812` and `4471-09` | Join them as `8812-4471-09` | `relationships` to accounts |
| Phone number in two fields | CRM | `212` and `555-0142` | Combine them as `+12125550142` | Pattern test |
| Tax IDs in note and transcript text, in several formats | Notes, call transcripts | `900 12 3456`, `900123456` | `AI_REDACT`, then a pattern pass for the formats it might miss | Pattern test that must return zero rows |
| A duplicate trade | Streamed trades | One trade ID sent twice | Keep one row | `unique` on `trade_id` |
| A restated file | Positions | `positions_2026-08-21_v2.csv.gz`, which corrects one cost basis in v1 and arrives with 2026-08-24's files | Keep the latest version | `unique` on business date, account and ticker |
| A closed position left in the file | Positions | `AAPL,0,0.00,0.00` | Drop it | Quantity greater than zero |

## Safeguards for problems that aren't planted

| Problem | Safeguard |
|---|---|
| A format nobody anticipated | `not_null` on every cleaned column. Sources never omit a value, so a null after cleaning means no rule matched. |
| A late or missing file | A dbt test that every batch source has a `LOADED` file for every trading day through the latest recorded close, set to error. The silver build fails, and gold keeps the last complete day with its as-of date. |
| A file cut short | The load audit compares rows loaded with rows expected, and silver ignores any file it doesn't mark as loaded. |
| A stalled stream | Source freshness every five minutes while streaming runs, set to warn. Gold stops moving but holds no bad data. |
