# Wealth Management Warehouse and Advisor Assistant on Snowflake

A data warehouse and AI assistant for wealth-management advisors, built end to end on Snowflake. Public research and private client data live in one platform, and permissions are enforced on the data itself.

## Why This Project?

I wanted to explore the areas where Snowflake differentiates itself from competitors, and use the platform to solve a real-world business problem. In order to better understand a few key features of Snowflake, as well as to learn how they fit together by building out a full product, I chose to build a data warehouse and AI tool for wealth management. There are a few reasons for this:

1. One of Snowflake's largest verticals is finance.
2. Analysis of sensitive customer data and financial data alongside publicly accessible data all in one place allows for a good demonstration of the guardrails that can be put in place with Snowflake and Cortex.
3. Wealth Management is an area where I think Data and AI can be useful, but people still want to have human touchpoints and oversight. A data warehouse like this in snowflake allows for a good mix of automation and AI, but also still allows traditional research and analytics. 


> **Status:** In design. Sections marked _TODO_ are not written or built yet.
>
> Independent portfolio project, not affiliated with or endorsed by Snowflake Inc. All client data is synthetic. Nothing here is investment advice. The purpose of this project is to demonstrate the capabilities of Snowflake, and AI in the wealth management space.

## Contents

1. [Overview](#overview)
2. [Getting started](#getting-started)
3. [The demo](#the-demo)
4. [Who uses it](#who-uses-it)
5. [Why Snowflake](#why-snowflake)
6. [Why Cortex: where it enforces permissions, and where it doesn't](#why-cortex)
7. [Data sources and caveats](#data-sources-and-caveats)
8. [Architecture decisions](#architecture-decisions)
9. [Architecture diagram](#architecture-diagram)
10. [Data flow](#data-flow)
11. [Sources and landing](#sources-and-landing)
12. [Bronze](#bronze)
13. [Silver](#silver)
14. [Streaming](#streaming)
15. [Gold](#gold)
16. [AI layer](#ai-layer)
17. [Governance](#governance)
18. [Roles](#roles)
19. [Cost management](#cost-management)
20. [Roadmap](#roadmap)

## Overview

### What this is

A data warehouse and AI assistant for a wealth-management firm. Advisors, compliance officers and other employees ask questions in plain English and get answers drawn from public research and the firm's private client data. A typical advisor question:

> _"Which of my clients hold companies that added new tariff risk language in their latest 10-K, and what should I tell them?"_

Answering it means joining two kinds of data:

| Kind | Examples | In this project |
|---|---|---|
| Public research | SEC filings, market prices | Real. Filings are read in place from the Snowflake Marketplace, and closing prices and dividends come from Yahoo Finance through the landing layer. Every valuation uses real closing prices. Only the intraday prices streamed during demos are simulated (see [Caveats](#caveats)). |
| Private client data | Households, accounts, holdings, risk profiles, meeting notes, recorded client calls | Synthetic, generated to resemble a real firm's records |

Two goals drive the design:

- **Answers without SQL or Python.** Most people who need answers from a firm's data can't write queries, so their questions queue up for the data team or never get asked. Here, non-technical employees can ask in plain English, while also allowing more technical users to use SQL and Python against the same governed data. The assistant turns each question into a governed query over the warehouse or a search over filings and client documents, and returns the answer with the SQL or passages behind it.
- **AI on sensitive data in a regulated industry.** Client data never leaves Snowflake's governance boundary. The grants, row access policies and masking policies that govern SQL also govern what the AI can see. An advisor's assistant reads only that advisor's clients, and when a column is masked for a user, the model sees the masked value too. Client outreach drafted by AI goes to a human review queue and is never sent automatically, and every query the agent runs is recorded for audit.

The rules live on the data, not in application code, so SQL, the semantic layer, search and the agent all inherit them. Where a Cortex feature doesn't inherit them by default, this project says so and shows the design that closes the gap (see [Why Cortex](#why-cortex)).

Four business roles are built to show the contrast:

- **Advisor:** two advisor users share this role. Each sees only their own clients, with tax IDs partly masked. They get different answers to the same question, because row scope comes from the data, not the role.
- **Branch manager:** sees every client of the advisors in their branch, with tax IDs, account numbers and dates of birth masked, and approves or rejects AI-drafted outreach before it can go to a client.
- **Compliance:** sees all client data across every branch, unmasked and read-only.
- **AML officer:** the only role that can read suspicious-activity flags, and never through the agent.

Research analysts, marketing and the other roles are designed and documented in [Who uses it](#who-uses-it), but not created.

### What this isn't

- **Not a production system.** It runs on one trial account with 97 companies, about 200 synthetic clients, and four of the thirteen roles it designs. Scale limits and simplifications are listed in [Data sources and caveats](#data-sources-and-caveats).
- **Not an advice engine or an autonomous agent.** It drafts talking points for a licensed advisor to review. Nothing reaches a client until a person approves it.

## Getting started

The project is built in numbered steps. The code is grouped by what it builds:

- **`snowflake/`** holds the SQL that admin roles run: `platform/` for the account, roles, warehouses, databases and governance, and `bronze/` for the raw tables. `snowflake/run_stepN.sh` runs a step's scripts in order, then the step's throwaway test in `snowflake/tests/`, which checks everything the step adds.
- **`pipeline/`** holds the Python that fetches, generates and delivers data, run by Prefect.
- **`dbt/`** holds silver, gold and the rest, which the transform service builds.

The first three steps are below.

### Prerequisites

- macOS or Linux, with `openssl`
- [uv](https://docs.astral.sh/uv/), and Snowflake CLI installed with it: `uv tool install snowflake-cli`

### 1. Create the trial account

1. Sign up for a [Snowflake trial](https://signup.snowflake.com/): **Enterprise** edition, which masking and row access policies need, on **AWS** in **US East (N. Virginia)**. The trial includes $400 of usage or 30 days, whichever runs out first: about 133 credits at $3 a credit.
2. Sign in to Snowsight as the user you created and turn on MFA. This user holds ACCOUNTADMIN, and it's the admin login that every setup script runs as.
3. Add a credit card to the account. Self-service trials keep AI features off until you do, and the project uses Cortex throughout. Adding a card doesn't upgrade the account or end the trial, and AI usage still comes out of the free balance.
4. In your Snowsight profile, verify your email address and turn on email notifications for resource monitors. Budget alerts go only to verified addresses, and the resource monitors warn at 75% of their quotas.
5. Note your account identifier, `<orgname>-<accountname>`, from the account details in Snowsight.

### 2. Run the step 1 scripts

Step 1 lays the foundation and loads no data: account settings, roles and users, warehouses, databases and schemas, governance objects, grants and cost limits.

1. Make key pairs for your admin login and the four service users:

   ```bash
   snowflake/make_keys.sh
   ```

   The keys go in `~/.snowflake/keys`, outside the repo, readable only by you. The script ends by printing four statements that register your admin key: run them all in a Snowsight worksheet. They look your user up with `CURRENT_USER()`, so you don't type its name, which must match exactly.

2. Add a Snowflake CLI connection named `wealth_admin`, using the `LOGIN_NAME` that `DESCRIBE USER` showed, which for a trial account is often your email address. Key-pair sign-in fails with "JWT token is invalid" if `--user` is anything else, even your user name:

   ```bash
   snow connection add --no-interactive --default \
     --connection-name wealth_admin \
     --account <orgname>-<accountname> \
     --user <your login name> \
     --authenticator SNOWFLAKE_JWT \
     --private-key-file "$HOME/.snowflake/keys/admin.p8" \
     --role SYSADMIN
   snow connection test -c wealth_admin
   ```

   `--default` makes it the connection `snow` uses when none is named, so a command can't land in another account by accident. The setup scripts always name it anyway.

3. Run the scripts and the test, with your verified email address for budget alerts:

   ```bash
   snowflake/run_step1.sh you@example.com
   ```

   It runs the seven scripts in order, then the test. It ends with a count of passed and failed checks, followed by any warnings the scripts reported, such as budget alerts that couldn't be set. Every script is safe to rerun: a rerun adds anything missing and puts settings, policies and functions back to what the scripts say. To rerun only the test, use `snowflake/run_step1.sh --test-only`. The email address goes to Snowflake at run time and is never written to a file.

| Script | Runs as | What it does |
|---|---|---|
| `01_account.sql` | ACCOUNTADMIN | Keeps AI processing in AWS US regions, sets Mountain Time, revokes AI access from PUBLIC, gives SYSADMIN and SECURITYADMIN their extra privileges, and sets your login's defaults |
| `02_roles_and_users.sql` | SYSADMIN | The nine custom roles, each granted to SYSADMIN; the four service users with their keys; the five demo users |
| `03_warehouses.sql` | SYSADMIN | Five standard X-Small warehouses with 60-second auto-suspend and statement timeouts, and who may use each |
| `04_databases.sql` | SYSADMIN | `WEALTH` with its seven managed-access schemas, the landing stages and file formats, and an empty `GOVERNANCE` |
| `05_governance.sql` | SECURITYADMIN | Takes over `GOVERNANCE`: tags, masking functions and policies, mapping tables, `MY_HOUSEHOLDS`, row access policies, the `HOUSEHOLD_ROWS` tag on `GOLD`, and the role conflicts view |
| `06_grants.sql` | SYSADMIN | The access table in [Roles](#roles), as current and future grants, and each warehouse's cost center tag |
| `07_account_after.sql` | ACCOUNTADMIN | AI access for the six roles that use it, `READ SESSION` for the review app, `EXECUTE TASK` for drafting, the resource monitors and the account budget |
| `test_step1.sql` | Each role in turn | Checks all of the above, including what each role can and can't see in a test gold table and a test flags table, and what someone who is both advisor and branch manager sees. A check that expects a refusal passes only on an access error. It removes everything it made. |

After step 1:

- **Your login defaults to SYSADMIN**, with no secondary roles. Switch to ACCOUNTADMIN only for account-level work.
- **Every custom role rolls up to SYSADMIN**, so SYSADMIN sees all data unmasked (see [Roles](#roles)). Demos run as the demo users.
- **The demo users have no passwords yet.** Each gets a password and MFA before the first demo.

### 3. Run step 2

Step 2 loads the data into bronze: six months of real closing prices and dividends from Yahoo Finance, and the synthetic firm's custodian, CRM and compliance files, each through the landing stage. It also loads the access mappings, uploads the investment policy statements, and has Cortex write the notes, emails and call transcripts.

1. In Snowsight, as ACCOUNTADMIN, get the free "Snowflake Curated Data (Free)" listing from the Marketplace. Note the database it creates, such as `SNOWFLAKE_CURATED_DATA_FREE`.

2. Set up the pipeline. Copy `pipeline/.env.example` to `pipeline/.env`, which git ignores, and fill in your account identifier and that database's name. Then install it:

   ```bash
   (cd pipeline && uv sync)
   ```

3. Run the scripts and the test, from the repo's root:

   ```bash
   MARKETPLACE_DB=SNOWFLAKE_CURATED_DATA_FREE snowflake/run_step2.sh
   ```

   It ends the way step 1's does, with the checks' counts and any warnings. The checks that need data print `SKIP` until the backfill and the mappings are loaded.

   | Script | Runs as | What it does |
   |---|---|---|
   | `08_marketplace.sql` | ACCOUNTADMIN | Lets the transform service read the listing, and no one else |
   | `bronze/*.sql` | SYSADMIN | The bronze tables, with their PII tags, `AML_ONLY` on the flags tables, and `LOAD_AUDIT` |
   | `test_step2.sql` | Each role in turn | Loads small test files the way the flow does, including broken ones, and checks what lands, what's rejected, and who can read it. It removes everything it made. |

4. Start Prefect, which runs on this machine, and serve the flows. In one terminal:

   ```bash
   cd pipeline
   uv run prefect config set PREFECT_API_URL=http://127.0.0.1:4200/api
   uv run prefect server start
   ```

   In another, from `pipeline/`, run `uv run wealth serve`. It schedules `catch_up` for 07:00 Mountain every weekday, and serves `first_run`, `daily_batch` and `ips_documents` to run by hand.

5. Run `first_run` once, from the Prefect UI at `http://127.0.0.1:4200`. It loads dbt's seeds, writes the mapping files and uploads the policy statements. It then downloads the six months of prices, about 101 requests to Yahoo, records them in `PRICES_DAILY`, and generates and loads the 126 history days. A rerun picks up where it stopped.

6. Load the access mappings, as SECURITYADMIN, from the repo's root:

   ```bash
   snowflake/run_step2.sh --mappings
   ```

7. Write the notes, emails and call transcripts, with the Prefect server still running: these commands take the same one-at-a-time slot as the flows. Set `NOTES_MODEL=claude-sonnet-4-5` in `pipeline/.env`. Then, from `pipeline/`, run `uv run wealth notes --max-notes 20` and `uv run wealth calls --max-calls 5` to check the cost of the first few against the estimate, and `uv run wealth notes` and `uv run wealth calls` for the rest. Each daily run after that writes the day's notes and calls itself.

From then on, `catch_up` runs each weekday morning and brings the data up to the demo's today, the latest date in the Marketplace listing, which runs about three months behind the real calendar (see [Caveats](#caveats)).

### Later steps

_TODO_: the silver and gold models, the AI layer, and how to start a streaming demo.

## The demo

The demo runs on data that's already loaded. Gold and the AI layer read stored tables that keep their data between runs, so nothing needs to run during a demo except the questions. It goes in four parts.

1. **How the data got here.** The Prefect flow runs that generated each day's files and loaded them, the load audit's record of every file, and dbt's lineage from bronze through silver to gold, with the tests that stood between each layer.
2. **What the data is.** Gold's views: households, holdings, performance, allocation and fees, valued at real closing prices. Then a few of the problems the sources planted, as they arrived in bronze and as silver repaired them.
3. **Governance and roles.** The `PII` tag and its masking, the row access policies and `MY_HOUSEHOLDS`, the secure views that are the only way into gold, and the roles in [Who uses it](#who-uses-it).
4. **Each demo user, signed in by hand.** Each one signs in with their own password and MFA, so the session is theirs, not an admin's pretending to be them:
   - **Advisor A and Advisor B** ask the assistant the same question and get different answers, each about their own clients, with tax IDs showing the last four digits.
   - **The branch manager** sees both advisors' clients with tax IDs, account numbers and dates of birth masked, and works the review queue.
   - **Compliance** sees every branch unmasked, and the agent's audit trail.
   - **The AML officer** reads the suspicious-activity flags, which no other role can see, and has no assistant at all.

The AI features each user shows are described in [AI layer](#ai-layer). A streaming demo, with live prices and alerts, comes with the [Streaming](#streaming) step.

## Who uses it

The personas are deliberately granular. Each maps to its own Snowflake role (see [Roles](#roles)), and one person can hold several, as people do in real firms.

Four business roles are built: **Financial advisor**, **Branch manager**, **Compliance officer** and **AML officer**, plus five service roles. Together they show three different row scopes (one advisor's book, one branch, the whole firm), masked and unmasked PII, a supervised approval step, and data that only one role can read, never through an agent. The other personas are designed and documented here so the role model is complete, but they are not created, to keep the project's scope manageable.

### Business users

| Persona | Status | Sees | Does not see | Works through |
|---|---|---|---|---|
| Financial advisor | **Built** | Their own households: holdings, performance, notes, call transcripts and alerts. Tax IDs show the last four digits only. | Other advisors' clients. AML records. | Agent; review queue as author |
| Branch manager | **Built** | Every household in their branch. Client names and draft text stay visible so they can supervise outreach. | Tax IDs, account numbers and dates of birth, which are masked. Other branches. AML records. | Agent; review queue as approver for their branch |
| Compliance officer | **Built** | All client data across every branch, unmasked, plus the review queue and the agent's audit trail. Read-only. | Suspicious-activity flags, which are reserved for the AML officer. Can't change data, grants or policies, or approve drafts. | Agent; review queue (read-only); audit views |
| Client service associate | Documented | The households of the advisors they support, for servicing | Tax IDs. AML records. Clients of advisors they don't support. | Agent |
| AML officer | **Built** | KYC and AML records, including suspicious-activity flags, with tax IDs, dates of birth and account numbers unmasked | Holdings, performance, notes and call transcripts. Can't use the agent. | Views in the `AML` schema |
| Research analyst | Documented | Public filings, market data and risk-theme tags | Any client data | Filings search; agent limited to filings |
| Marketing analyst | Documented | Client counts and AUM by segment, with a minimum group size | Individual clients | Aggregate marts |
| Billing and operations analyst | Documented | Accounts, AUM, fee schedules and billing marts, with account numbers for custodian reconciliation | Notes, call transcripts, tax IDs and AML records | Billing marts |
| Firm leadership | Documented | AUM, flows and revenue by firm, branch and advisor | Client-level PII | Dashboards; agent over firm KPIs |

### Platform users

| Persona | Status | Responsibility | Data access |
|---|---|---|---|
| Data engineer | Documented | Pipelines from landing through gold | All layers, with PII masked |
| Governance admin | Documented | Tags, masking and row access policies, classification, role design | Policies and metadata, not client data |
| FinOps owner | Documented | Warehouses, budgets, resource monitors, cost dashboard | Usage and billing metadata only |
| Account admin | Documented | Break-glass only | Used rarely, and every use is audited |

Until the platform roles are created, SYSADMIN creates every object and grants access, SECURITYADMIN owns the governance objects, and ACCOUNTADMIN is used only for the few one-time account settings that need it (see [Roles](#roles)).

### Service roles

Non-human identities get their own roles, so no pipeline or service borrows an admin role. Each pipeline service signs in as a service user with key-pair authentication, and no business user holds any of them. Only the transform service is exempt from every row access and masking policy. The search owner and the drafting service are exempt from the household row policy only.

| Role | Status | Used by | Access |
|---|---|---|---|
| Ingest service | **Built** | The Prefect load flows and the streaming producer | Upload files to the landing stages, load them into bronze, and insert streaming rows. Nothing else. |
| Transform service | **Built** | Runs dbt, so it owns the silver and gold models, including the streaming Dynamic Tables | Reads every layer, all rows, unmasked. Dynamic Tables refresh with their owner's privileges, so an owner that saw masked values would write them permanently into silver and gold. |
| Search owner | **Built** | Owns the two Cortex Search services: filings, and client documents | Exempt from the household row access policy, so the client documents index covers every household. The index holds only redacted text, so it needs no unmasked values. |
| Drafting service | **Built** | Runs the task that drafts client outreach when an alert fires | Sees every client, since it drafts for every advisor, but only through the drafting input view. That view holds only the columns a draft needs, so tax IDs, account numbers and AML data can't reach a prompt. |
| Review app | **Built** | Owns the review-queue Streamlit app. No user signs in with it. | Reads the review queue and runs the two review procedures. The queue's row access policy still shows each viewer only their own households' drafts (see [Governance](#governance)). |

Details are in [Roles](#roles).

### Demo users

Each demo user has the matching role as their default role, because the agent takes its permissions from the default role.

| User | Role | Row scope |
|---|---|---|
| Advisor A | Financial advisor | Advisor A's households |
| Advisor B | Financial advisor | Advisor B's households |
| Branch manager | Branch manager | Every household in the branch that Advisors A and B both belong to |
| Compliance | Compliance officer | Every household in every branch |
| AML officer | AML officer | Every household's flags and flagged transactions |

Both demo advisors sit in the same branch, so the branch manager reviews drafts from both. The synthetic book also includes advisors and branches with no demo user, so the compliance view is visibly wider than the branch manager's.

### One person, several roles

This subsection describes the design. Each demo user holds one role, so the demo doesn't show combined roles. The step 1 test checks the masking rule below with a temporary role that holds both the advisor and branch manager roles.

Real firms combine jobs. A producing branch manager also advises clients, an associate supports three advisors, and a compliance officer may cover AML. The design handles this in four ways:

- **Access is additive.** Policies check every role active in the session with `IS_ROLE_IN_SESSION()`, not only the primary role, so a combined role sees every household either part may see. The agent takes its permissions from the user's default role, so a person with a combined job gets a composite role as their default, for example a producing branch manager role that inherits both the advisor and branch manager roles.
- **Advisor-level values follow the household, not the role.** The gold views pass each row's household to the masking functions, which show advisor-level values only for the user's own clients. A producing branch manager sees their own clients as an advisor would and the rest of the branch as a branch manager would, not the last four tax ID digits of every client in the branch.
- **Row scope comes from mapping tables keyed on the user, not from roles.** The advisor-to-household and associate-to-advisor mappings are many-to-many. A person who serves two books, or a household served by two advisors, needs no new roles.
- **Some combinations are conflicts, not unions.** No one approves their own outreach draft, even if they hold both the advisor and branch manager roles, because the review queue requires the reviewer to differ from the author. Snowflake doesn't block incompatible role pairs such as advisor plus compliance, so an audit view flags any user who holds both (see [Governance](#governance)).

## Why Snowflake

### What a wealth firm needs from its data platform

| Need | Why it's hard | What this project uses |
|---|---|---|
| Protect client PII everywhere it goes, including AI | PII spreads across layers, BI tools, notebooks and now LLM prompts, and each tool tends to bring its own access model | Tag-based masking, row access policies and sensitive-data classification, enforced by the query engine for SQL, Python, semantic views and AI functions, and for search through policy inheritance (in preview) |
| Prove who saw what, and what an AI did on whose behalf | Regulators and auditors ask for evidence, and AI agents add a new kind of actor to account for | Access and query history with agent attribution, and an append-only review queue |
| Combine public research with private client data | Research data usually arrives as vendor files that need their own pipelines | Marketplace data read in place, with no copies and no ingestion jobs. Here, that's the SEC filings. Prices come in through a pipeline, because the free listing runs a quarter behind and has no dividends. A paid listing would remove it. |
| Run batch, streaming, BI and AI on one copy of the data | Each workload usually gets its own system and its own copy | A separate warehouse per workload, Snowpipe Streaming, and Dynamic Tables |
| Run with a small data team | Infrastructure tuning consumes the team | A managed service with no indexes, vacuuming or cluster tuning beyond choosing a warehouse size, plus serverless ingestion |
| Keep spend predictable | Consumption pricing worries finance | Per-second billing, auto-suspend, resource monitors, budgets and cost-attribution tags |
| Let non-technical staff ask questions safely | Natural-language tools often bypass the governance that applies to SQL | Cortex Agents with a semantic view and Cortex Search, which inherit the same policies, with the gaps described in [Why Cortex](#why-cortex) |

### Compared with the alternatives

Every major platform now offers row- and column-level security, and most can call an LLM from SQL. The difference that matters here is how far one set of policies reaches. In this project, the same policy objects govern SQL, Python, the semantic view, AI functions, search (through a preview feature) and the agent, all in one engine.

| Alternative | Where it's strong | Where Snowflake has the edge for this project | Where I'd expect Snowflake to lose |
|---|---|---|---|
| Databricks | Data science and ML engineering, custom model training, Spark and open table formats, notebook-first teams. Unity Catalog applies row filters, column masks and attribute-based policies to tables. | **Policy model:** Snowflake's row access and masking policies reach its search service, in preview and through its SQL search functions, as well as tables, views and AI functions. Databricks vector search indexes don't enforce Unity Catalog row filters or column masks, and can't be built from tables that have them, so per-user retrieval over private notes has to be secured some other way. **Marketplace:** roughly even. Both share data without copying it, and this project's free SEC data happens to be on Snowflake's. Databricks' sharing protocol is open, so recipients don't need Databricks. | A team centered on data science or custom models, or a mandate for open formats everywhere. Snowflake can answer the second with Apache Iceberg tables. |
| Google BigQuery | Serverless from the start, deep Google Cloud and Gemini integration, row-level security and column-level access controls | Runs on AWS, Azure and Google Cloud, and shares data across clouds and regions, which matters when a firm or its data vendors run on AWS or Azure | A firm standardized on Google Cloud |
| Microsoft Fabric | Tight integration with Power BI and Microsoft 365, one capacity purchase, OneLake | Fabric workloads draw on one shared capacity by default, with smoothing and throttling when it's exceeded, though Spark can now be billed separately. Snowflake gives every workload its own warehouse, so streaming, transformations and the agent never compete for one pool. Snowflake also works with Power BI. | A Microsoft-first firm where licensing and Power BI drive the decision |
| Amazon Redshift | AWS-native, a serverless option, zero-ETL from AWS databases, Amazon Bedrock integration, row-level security and dynamic masking | Less tuning, and search, the semantic layer and agents under one set of policies, instead of assembled from separate AWS services | An AWS-first firm with committed AWS spend. Eligible Snowflake purchases through AWS Marketplace can count toward part of that commitment. |

### Where Snowflake needs care

- **Spend.** Consumption pricing rewards guardrails and punishes their absence, which is why cost management is its own section.
- **Preview features.** The governed client documents search depends on Cortex Search policy inheritance, which is in public preview.
- **Storage format.** Standard tables use Snowflake's own format. Apache Iceberg tables are the open-format option, and this project doesn't use them.
- **Region coverage.** Cortex models and features vary by region. Cross-region inference fills the gaps by sending prompts and responses to another region for processing. Nothing is stored there, but a firm with data-residency rules still has to approve it.
- **Usage data lag.** Account usage views can lag by up to a few hours, so cost and audit dashboards aren't real time.
- **Record retention.** Time Travel and Fail-safe are recovery features, not a records-retention system. For regulated retention, Snowflake offers immutable (write once, read many) backups with retention locks. This project doesn't use them.

## Why Cortex

Cortex is Snowflake's AI layer. This project uses three parts of it, plus a semantic view:

- **AI functions**, which call LLMs from SQL
- **Cortex Search**, for retrieval over text
- **Cortex Agents**, which plan each answer and call tools: text-to-SQL over the gold semantic view for structured questions, and the search services for text

Users reach the agent through Snowflake Intelligence. Advisors and branch managers work the review queue in a small Streamlit app.

### Why Cortex instead of an external LLM API

The usual alternative is an application that sends data to an LLM provider's API, with a separate vector database for search.

| | Cortex | External LLM API |
|---|---|---|
| Where the data goes | It stays in Snowflake. Cross-region inference is limited to AWS US regions, so a prompt may be processed in another US region, and nothing is stored there. | It's sent to a third-party provider. |
| Where permissions live | On the data. Grants, row access policies and masking policies apply to AI the same way they apply to SQL, with the exceptions listed below. | In application code, where they drift from the rules on the data |
| What there is to run | Nothing extra. Functions, search services and agents are database objects. | API keys, a vector database, sync jobs and prompt logging |
| Audit | Access and query history record which agent ran a query and on whose behalf. | Whatever logging the application builds |
| Billing | Snowflake credits, visible in the usage views | A separate bill for each provider |

Trade-offs I accept:

- **The model catalog is curated and varies by region.** A model may be available through its provider's API but not in this account's region.
- **Less control.** Retrieval ranking and agent orchestration can't be tuned as far as in a hand-built stack.
- **New features.** Several features this design depends on are recent, and governed search is in preview.
- **Cost scales with data.** LLM pricing is per token, so the AI functions run once per new row in the pipeline and their results are stored (see [Silver](#silver)), instead of running on every query.

### How Cortex is used

| Feature | Used for | Runs |
|---|---|---|
| AI_PARSE_DOCUMENT, AI_EXTRACT | Pull target allocations and concentration limits from investment policy statements, and parse each statement into passages for search | Once per new document |
| AI_EXTRACT, AI_CLASSIFY | Tag risk themes such as tariffs, interest rates and litigation in each 10-K's risk factors and MD&A, and flag themes that are new since the prior year's 10-K | Once per new filing |
| AI_REDACT and summarization | Redact every passage of client text before search indexes it, and summarize each advisor note and client call with its action items | Once per new note, call, statement or approved message |
| AI_COMPLETE | Draft client outreach when a concentrated position drops sharply. The advisor edits and submits the draft, and the branch manager approves or rejects it. | Once per alert |
| Cortex Search | Two services: one over filings (public), and one over client documents (governed): advisor notes, client emails, call transcripts, investment policy statements and approved outreach | The index refreshes as new rows arrive |
| Cortex Agents | Answer questions in Snowflake Intelligence, using text-to-SQL over the gold semantic view and the two search services, and combine the results | At question time |

The extraction, classification and redaction functions use models that Snowflake manages. For AI_COMPLETE and the agent, the model is chosen at build time from what's available in the account's region. Access to each model is granted per role through Snowflake's model access controls.

### Where Cortex enforces permissions, and where it doesn't

| Surface | What holds by default | What doesn't | Design here |
|---|---|---|---|
| AI functions in SQL | They receive values after the caller's policies are applied, so a column masked for the caller reaches the model masked. | Pipeline tasks run as service roles, so the policies reflect the service, not an end user. Masking only hides values; it doesn't decide what a model should receive. | Automated AI reads purpose-built AI input views. Each holds only the columns one task needs and is granted only to that task's service role. Enrichment summarizes the redacted copy of each note, so summaries never contain PII. For interactive questions, the model sees what the user sees, and masked text columns return a clear placeholder such as `[WITHHELD]`, so the model treats them as withheld rather than as data. |
| Agent text-to-SQL over the semantic view | Generated SQL runs with the user's role and respects grants and policies. | A semantic view runs with its owner's rights, so a policy on the view alone wouldn't protect the data. | The semantic view is built on gold's secure views, which filter and mask for the user who asks. Snowflake requires that user's role to have SELECT on whatever the semantic view reads, and here that's the views, so business roles never need the tables (see [Gold](#gold)). |
| Suspicious-activity flags | — | Any role allowed to see them would also expose them to that role's agent sessions. | The flags sit in their own tables, in bronze and silver. Their row access policy shows rows only to the AML officer role and the transform service that builds them, and never while an agent is running, checked with `IS_AGENT_ACTIVATED`. The AML officer role also has no access to AI features. |
| Cortex Search over filings | — | The service runs with its owner's rights. | No change needed, because filings are public. |
| Cortex Search over client documents | — | The service runs with its owner's rights by default, so every caller would see every household's documents. | Policy inheritance (preview) applies the passages table's row access policy for each caller, through the SQL search functions. The index holds only redacted text, so it needs no masking. The search owner role is exempt from the policy so the index covers every household. If the agent's built-in search tool can't use a governed service, a caller's-rights procedure wraps the search as a custom tool. If inheritance isn't available, each household's documents are summarized into a governed table that the agent reaches through text-to-SQL instead. |
| Cortex Agent | Tools run with the user's default role. | Part of the docs says the role selected in the session isn't used. | Each demo user's default role is their only role. |
| Streamlit review queue | — | The app runs on the warehouse runtime, with its owner's rights, and `CURRENT_ROLE()` returns the owner's role, so a policy can't check the viewer's role. | The app's owner role is granted `READ SESSION`, so row access policies see the viewer through `CURRENT_USER()`. The queue's policy limits rows by the viewer's mapping, only advisors and branch managers can open the app, and the owner role can read nothing but the queue (see [Governance](#governance)). |
| Access to AI features and models | — | The CORTEX_USER and COPILOT_USER database roles are granted to PUBLIC by default. | Both are revoked from PUBLIC, and AI function and model access go only to the roles that need them. |
| Audit | Access history records which agents touched which objects, and query history records the type of agent that ran each query. | — | An audit view shows what the agent queried and on whose behalf. |
## Data sources and caveats

Public research data is real: SEC filings are read in place from the Snowflake Marketplace, and closing prices and dividends come from Yahoo Finance. All private client data is synthetic. That split mirrors real firms, which combine public or licensed research with their own confidential client records.

### Company universe

The universe starts from the S&P 100 as it stood on September 9, 2026, the latest date in the Marketplace listing when the list was taken (see [Caveats](#caveats)). Companies with more than one share class, such as Alphabet, count once. One member is left out: Honeywell Aerospace (HONA), whose first close, on June 15, 2026, falls inside the six-month history, so its holdings would have no price before then. Fourteen members are replaced, because the free listing doesn't have their risk factors and MD&A as separate sections: in their place are the next fourteen largest S&P 500 companies by market value on that date whose filings do (see [Caveats](#caveats)). Two more are left out with no replacement, Booking Holdings and FedEx, because Yahoo shows a split for each during the six-month history (see Corporate actions in [Caveats](#caveats)). That leaves 97 companies. The list and its source are saved in the repo as a seed file.

- **Why this list.** It's a recognized, published list, so nobody can say the companies were chosen for interesting filings. The fourteen replacements follow a fixed rule, size first and then whether the listing has both sections and Yahoo's prices pass the checks, which says nothing about what the sections contain. Large companies are what wealth clients most often hold, and they file the most detailed disclosures. The S&P 100 isn't strictly the 100 largest companies, because S&P balances sectors. That suits this project, since risk themes such as tariffs and interest rates hit sectors differently.
- **Survivorship bias.** I'm aware that choosing the index members on the demo's date and then looking back keeps only the companies that stayed large or grew. Companies that shrank, were acquired or dropped out of the index in that period are missing, so historical returns and risk look better than they really were. I accept that because this project demonstrates the platform, not investment results, and its performance figures shouldn't be read as representative. A production build would use point-in-time index membership.

### Sources

Field-level schemas, sample records, volumes and the data-quality problems planted for the tests are in [docs/specs-data-sources.md](docs/specs-data-sources.md).

| Domain | Included | Excluded | Source | Why |
|---|---|---|---|---|
| SEC filings | 10-K, 10-Q and 8-K text and fundamentals for the [company universe](#company-universe) over two fiscal years | — | Snowflake Marketplace (real) | The research half of every advisor question. Read in place, with no pipeline to build. |
| Market prices | Daily closing prices and dividends for the 97 companies and four ETFs | Intraday market data | Yahoo Finance, through the open-source yfinance library (real) | The end-of-day price of every position on every day, including the six months of history, and the dividends paid on holdings. The free Marketplace listing has closes too, but no dividends, and its only close may be the after-hours price rather than the official one. The ETFs serve as benchmarks and also hold the bond and international parts of model portfolios, since the 97 companies are all US stocks. |
| Security master | Ticker, CIK, company name, and GICS sector | CUSIP, ISIN, GICS industries and sub-industries, geographic revenue exposure, FX rates | The universe seed | Ticker and CIK are enough to join holdings to filings, and the sector is enough to group them. CUSIP and ISIN are licensed data. Every holding is in US dollars, so FX adds nothing. |
| Client and household profile | Demographics, risk tolerance, tax filing status, households and relationships, beneficiaries, KYC status | Full KYC case records | Synthetic (Python) | This is the PII that the masking and row access policies protect. Case management is a system of its own. |
| Investment policy statements | About 25 short PDFs with target allocations and concentration limits | — | Synthetic PDFs | Cortex extracts each client's concentration limit, which sets the threshold for streaming alerts, and the text is searchable, so an advisor can ask what a client's statement says about restrictions. This shows document AI on private data. |
| Accounts and custodial holdings | Account numbers, account types (taxable, IRA, Roth IRA, joint, trust), custodian IDs, daily position snapshots with quantity, total cost basis and market value, cash | Tax lots; 401(k) accounts | Synthetic, generated from model portfolios matched to each client's risk profile, with some planted concentrated positions | Needed for AUM, allocation and concentration. A 401(k) is held by the employer plan's record keeper, not the firm's custodian, so it's a held-away asset and is excluded along with financial planning. |
| Transactions and cash flows | Buys and sells, dividends, deposits, withdrawals, advisory fee debits | Corporate actions; transfers between accounts | Synthetic: history loaded in batch, new trades streamed | Needed for positions, cash and time-weighted returns. Corporate actions are complex enough to be a project of their own. |
| Suspicious-activity flags | A handful of flags, each linked to the transactions that triggered it, from patterns planted in the transaction history | Investigations, case notes, regulatory filings | Synthetic extract from a stand-in compliance system | Shows the most restricted data in the firm: a table only the AML officer can read, and never through an agent. The flags point at real rows in the transaction history, so the evidence can be traced. |
| Simulated price ticks | Ticks every five seconds on days the stream runs, moving at random from the previous close, plus scripted sharp drops | — | Synthetic, streamed | Prices for live holdings and alerts while the stream runs. End-of-day valuations use the real close. Real intraday data is licensed, and simulated ticks show the same patterns. |
| Advisor meeting notes and client emails | About 1,100 notes and emails, with PII planted in the free text | — | Synthetic, generated with Cortex | Unstructured private data for governed search, summarization and redaction |
| Client call transcripts | About 270 recorded calls, each linked to its client and the household's advisor, a third of them opening with an identity check that puts PII in the text | Call audio and transcription | Synthetic, generated with Cortex, from a stand-in call recording system | The client's own words beside the advisor's notes, so the assistant can say what a client asked for and when. Searchable, and queryable by client, advisor and date. |
| Advisor, billing and operations | Branch and advisor hierarchy; many-to-many advisor-to-household and associate-to-advisor mappings; a tiered AUM fee schedule with household breakpoints; the trade blotter; the audit trail | Revenue splits and advisor compensation | Synthetic. The trade blotter is the streamed trades. The audit trail comes from Snowflake's access history and the review queue. | The mappings drive row access, and the fee schedule drives billing. Compensation is HR data with its own governance and isn't needed here. |
| Financial planning and alternatives | — | Net worth statements, held-away assets (including 401(k) plans), real estate, liabilities, retirement projections, insurance, private-fund capital calls | — | No demo question needs it, and each item is a project of its own. These are roadmap candidates. |
| 13F institutional holdings | — | All | — | 13F filings cover institutional managers' quarterly, long-only US stock positions, and most of those positions fall outside the 100-company universe. Model portfolios produce holdings that fit each client's risk profile and IPS. |

### Caveats

**Dates: the demo runs about three months behind the real calendar**

- **Every source stops at the same date, and the demo treats that date as today.** The free Marketplace listing publishes with a one-quarter lag: on December 9, 2026, its latest close and its latest SEC filing were both from September 9, 2026. So the demo's today is the listing's latest date, and nothing in the warehouse is dated after it. That includes the closing prices and dividends from Yahoo Finance, which has current data but is never asked for a later date.
- **Why not run on the real date.** December prices next to September filings would mislead: an advisor could see a stock react to news in a 10-K the assistant can't find yet. Running everything as of one date keeps every answer consistent with what was public on that date.
- **The demo's today moves forward with the listing.** The listing appears to roll forward a day at a time, so the daily flow still adds one business date at a time. If it turns out to jump a quarter at once, the demo's today jumps with it, and the flow catches up the missed days in order.
- **There are two clocks.** Business dates, prices, filings and every synthetic record follow the demo's calendar. Timestamps the platform writes itself, such as load times, the load audit, access history and Prefect's run history, are real. A file for business date September 10, 2026 shows a load time in December 2026.
- **The history runs from March 9 to September 4, 2026,** 126 trading days, and the daily flow starts on September 8.
- **"Latest" means latest as of the demo's date.** Apple's latest 10-K, for example, is the one for fiscal 2025, because its fiscal 2026 10-K was filed after September 9, 2026.
- **A paid listing removes the lag.** The same rule would put the demo's today on the previous trading day.

**Company universe: fourteen S&P 100 members are replaced**

- **Why.** The assistant compares each company's risk factors (Item 1A) and MD&A (Item 7) across its last two 10-Ks. The free listing splits each 10-K into items, but for fourteen members it doesn't have both sections at a usable length:
  - **The sections are in an exhibit:** JPMorgan Chase, U.S. Bancorp, Wells Fargo, BNY, IBM, Chevron and Deere. Their Item 7, and for three of them Item 1A, is a one-line cross-reference to the annual report filed as an exhibit, which the listing doesn't hold.
  - **Only one 10-K in the item table:** GE Aerospace, Intel, McDonald's, Citigroup, Morgan Stanley and ConocoPhillips.
  - **A new CIK:** ExxonMobil reorganized under a holding company in July 2026, and its 10-Ks sit under the old CIK. A predecessor mapping would have kept it; replacing it keeps one rule for all fourteen.
- **What replaced them.** The next fourteen largest S&P 500 companies by market value on September 9, 2026, not already in the universe, whose last two 10-Ks have both sections, with a close before the history starts, no one-day move over 40% in it, and no split in Yahoo's prices. `snowflake/tests/probe_universe.sql` applies the filing and move rules and records each company's market value and checks; the price download checks for splits. In order of size: Dell, Palo Alto Networks, Arista Networks, Seagate, Analog Devices, Western Digital, Corning, TJX, Vertex Pharmaceuticals, Prologis, Parker Hannifin, Fortinet, Marathon Petroleum and Stryker. Ten larger companies were passed over: KLA, CrowdStrike and Marvell for a one-day move over 40% (most likely a stock split, which the project doesn't process), Welltower, Eaton and Progressive for filings without both sections, Newmont and Chubb for a section that swallowed the rest of the filing, and Sandisk and S&P Global, picked first and dropped once their prices were downloaded. Yahoo divides Sandisk's whole history by its 8-for-1 split after the window, and records S&P Global's spin-off on July 1, 2026 as a split. As a check on the ranking, three of the fourteen, Dell, Palo Alto Networks and Arista, joined the S&P 100 itself on September 21, 2026, as did Sandisk.
- **Why replace them rather than fill the gaps.** The sections exist, in the exhibits and in SEC EDGAR, but getting them means a second filings pipeline, built and tested for fourteen companies, beside a listing that's otherwise read in place with no pipeline at all. Replacing them keeps every filing coming from one source under one rule, and the assistant's risk-language answers cover every company it holds.
- **What it costs.** The universe leans away from banks and energy: four of the six largest US banks and all three energy companies in the S&P 100 are gone, and the only energy company among the replacements is a refiner, Marathon Petroleum, so questions about interest rates or oil prices see fewer of the companies most exposed to them. Eight of the fourteen are technology companies, two of them storage makers, so the universe leans further toward technology than the S&P 100 does. The investment policy statements' fossil-fuel restriction was dropped, since it would screen out one company. A production build would fetch the missing sections from SEC EDGAR instead.

**Market data**

- **Closing prices and dividends come from yfinance,** an open-source library, not affiliated with Yahoo, that reads Yahoo Finance's public endpoints. Yahoo's data is for personal use, which this project is. A firm would license its prices, from a paid Marketplace listing or a vendor's API. The repo holds no price data: the tests use made-up prices.
- **The fetch runs in Prefect, not in Snowflake.** In production, a Python procedure would call a licensed vendor's API through an external access integration, with the key in a Snowflake secret. Trial accounts don't offer external network access. The fetcher's only output is a file on the batch stage, so moving it later changes nothing downstream.

**Scale**

- One Snowflake trial account on Enterprise Edition, in one region, with no replication or failover.
- A real wealth firm would more likely run Business Critical Edition, which adds private connectivity to Snowflake and customer-managed encryption keys (Tri-Secret Secure).
- 97 companies, from the S&P 100 as of September 9, 2026, with fourteen members replaced by the next largest S&P 500 companies and two left out for a split (see above), plus four ETFs used as benchmarks and for the bond and international parts of model portfolios, with two fiscal years of filings. The universe has survivorship bias (see [Company universe](#company-universe)).
- About 200 synthetic clients in about 110 households, served by 8 advisors in 2 branches.
- Six months of position and transaction history. Filings cover two fiscal years, because the risk-language comparison needs them.
- Prefect runs on my machine, so scheduled flows run only while it's on.
- Four of the thirteen designed roles are created, plus five service roles.

**Synthetic data**

- All client, account, transaction, note and email data is synthetic. Names, tax IDs and account numbers are fake and describe no real person.
- Holdings come from model portfolios, not from real client behavior.
- **Intraday prices are simulated; closing prices are real.** Every end-of-day valuation, return and AUM figure uses the real close from Yahoo Finance. While the stream runs, live holdings and alerts use simulated ticks that move at random from the previous close, with scripted sharp drops during demos. The next morning, the real close takes over from the last tick. So a scripted drop lasts only for its session, and an alert can point to a drop that the closing prices never show. Trades streamed during a session execute at simulated prices, so returns move slightly away from what the real market alone would give.

**Simplifications**

- **401(k) plans** are treated as held-away assets and excluded.
- **Custodian prices** aren't sent separately. Position files carry quantity, total cost basis and market value, and silver derives the price as market value divided by quantity, and the average cost per share as cost basis divided by quantity, returning null when the quantity is zero. The market value is computed from the day's real close in `PRICES_DAILY`, so the derived price is a check, not a second price source: a dbt test fails the build if it differs from that close by more than a cent per share. Gold values every end-of-day position at that close.
- **Cost basis** is an average per position. There are no tax lots, so there is no tax-loss harvesting and no lot-level realized gains.
- **Returns** are time-weighted only. Money-weighted returns are an internal rate of return, which needs an iterative solver, so they're left out.
- **Corporate actions** such as splits and mergers aren't processed. Yahoo's closes are adjusted for splits, so a company that split during the history window is dropped from the universe before the first run. Booking Holdings, for a 25-for-1 split on April 6, 2026, and FedEx were dropped this way. FedEx didn't split: Yahoo records its spin-off of FedEx Freight on June 1, 2026 as a 1.241-for-1 split and adjusts the earlier closes, so a spin-off is treated as a split. A later split stops the daily flow until someone handles it. Because the demo runs three months behind, Yahoo's closes already reflect the split before the demo reaches its date, as Sandisk's 8-for-1 split did, so it's the price tests that catch it: a close that falls more than 40% in a day, or closes off a whole cent. A small split, such as 3-for-2, can take a few days to show.
- **Dividends** are real, but each is paid on the tenth trading day after its ex-dividend date, because Yahoo doesn't give pay dates. Most large US companies pay between a few days and four weeks after it.
- **Identifiers** are ticker and CIK only. CUSIP and ISIN are licensed; a production build would use a licensed security master, for example from a paid Marketplace listing.
- **Sectors** are GICS sector names as Wikipedia's S&P 500 list publishes them, from the same revision as the replacement companies, saved in the universe seed. GICS is licensed by S&P and MSCI, and a firm would take sectors from its licensed security master, with industries and sub-industries as well. ETFs have no sector.
- **Benchmarks** are ETF prices, such as SPY, standing in for index levels, which are licensed.
- **Currency** is US dollars only.
- **Fees** follow one tiered AUM schedule, with no revenue splits or compensation.
- **KYC and AML** cover a KYC status and suspicious-activity flags linked to the transactions that triggered them, with no case management.
- **New risk language** is detected by comparing each 10-K's risk factors with the prior year's 10-K. The 10-Q risk-factor section usually reports only material changes, so quarter-over-quarter comparisons would mostly come back empty.

**Security**

- The service users' private keys are referenced from a local `.env` file on my machine, which is excluded from the repo. Anyone holding those keys can act as the transform service and read every value unmasked. In production, the keys would live in a secrets manager and be used only by the deployment pipeline, and any interactive use of the transform or search-owner roles would trigger an alert.
- Every custom role is granted to SYSADMIN, for the sake of project setup. The policies count inherited roles, so anyone using SYSADMIN sees every row and every value unmasked (see [Roles](#roles)).
- Row access policies protect tables, not files on a stage. Here the ingest service both generates the suspicious-activity files and loads them, so it can read them before they reach bronze. In production, the compliance system would deliver them to its own stage, and a separate role that loads nothing else would load them.

**Assumptions to confirm on the trial account**

- The free listing's lag rolls forward a day at a time, rather than jumping once a quarter (see Dates, above).
- Risk-factor (Item 1A) and MD&A text: the free listing has both, split by item, for every company in the universe, because the fourteen S&P 100 members without them were replaced (checked 2026-12-09 for the original 99; the replacements are checked by `probe_universe.sql`).
- Cortex Search policy inheritance, in public preview since November 17, 2026, is available on a trial account.
- Tag-based row access policies, in public preview since July 2026, are available on a trial account.
- Yahoo Finance has each day's closes by 07:00 Mountain the next morning, when the daily flow runs. If they're late, the flow retries every 30 minutes for four hours, then fails, because no day's files are generated without its real close. The next run picks the day up.
- yfinance keeps working. Yahoo can change its endpoints without notice. If it does, the fetch fails rather than writing wrong data, and Massive's free plan is the fallback.
- A stream on a Dynamic Table can trigger a task. If it can't, the drafting task runs every minute instead.
- In a warehouse-runtime Streamlit app whose owner role has `READ SESSION`, `CURRENT_USER()` returns the viewer inside row access policies and owner's-rights procedures. Snowflake's docs imply it for policies without saying it outright. If it doesn't hold, the app filters by `st.user`, the viewer's identity in Python, and enforcement moves into the app's code.

## Architecture decisions

Each row records a choice, what I compared it with, why I chose it and what I gave up. The layer sections below go into detail.

### Platform and layout

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Account:** one trial account on Enterprise Edition in an AWS US region (US East 1, N. Virginia) | Standard Edition; Business Critical; another region | Masking, row access and aggregation policies need Enterprise or higher. AWS US regions have broad Cortex model coverage. | A real firm would more likely run Business Critical. With one account, development and production aren't separated. |
| **Cross-region inference:** allowed only within AWS US regions | Disabled; any region | A wider choice of models, while prompts stay in the US | Prompts can be processed in another US region. Nothing is stored there, but a firm with stricter residency rules would have to approve it. |
| **Database layout:** one `WEALTH` database with a managed-access schema per layer (`LANDING`, `BRONZE`, `SILVER`, `GOLD`, `AML`, `AI`, `APP`) | A database per layer; a single schema; regular schemas | Access can be granted layer by layer, and the whole database clones in one statement. With managed access, object owners, including the transform service, can't grant access to their own objects. Only the schema owner or SECURITYADMIN can. | Every new grant goes through an admin role, so each schema needs future grants, for example letting advisors read any new view in `GOLD`. |
| **Governance objects:** tags, policies and the advisor mapping tables live in a separate `GOVERNANCE` database, created by SYSADMIN and owned by SECURITYADMIN | A `GOVERNANCE` schema inside `WEALTH` | The roles that own the data can't change or drop the policies that protect it. The mapping tables decide who sees which rows, so they're security objects, not ordinary data. A row access policy reads them with its owner's privileges, so users never need access to the mapping tables themselves. Masking tags are set on columns, so a cloned table keeps its protection. | One more database to grant and deploy. SECURITYADMIN also manages every grant in the account, so owning the policies concentrates power in one role. A dedicated governance admin role would own them in production. |
| **Setup:** numbered SQL scripts run with Snowflake CLI. Each build step also has a throwaway test script. | Terraform; Snowsight worksheets | Plain SQL reads the same in the repo as in the account, and there's no state file to manage. A test script creates temporary objects, checks that every feature the step added works as designed, then drops them. | No drift detection. Terraform would show where the account no longer matches the code; here, rerunning a step's test script is the check. |

### Ingestion

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Orchestration:** Prefect, self-hosted on my machine, schedules data generation, file loads, the streaming producer and dbt | Snowflake tasks alone; Airflow; Prefect Cloud | Prefect is Python-native, which suits a pipeline that starts with Python data generators, and the open-source server is free, with no limits on runs. | Schedules run only while my machine is on. Prefect Cloud's free tier caps concurrency and compute too tightly to also run a streaming producer. |
| **Batch files:** a Prefect flow generates each day's files, uploads them to internal stages and loads them with `COPY INTO` | Openflow; Snowflake scheduled and triggered tasks; Snowpipe from an external S3 stage | In production, Openflow, Snowflake's managed ingestion service, would ideally bring in feeds such as custodian file drops. Here, one Prefect flow simulates the feed end to end, so it knows exactly when loading has finished and can start dbt. | Openflow would also bring managed connectors and monitoring for many source types, which a flow on my machine doesn't. |
| **Marketplace data (SEC filings):** read the shared database in place | Copy it into bronze | Always current, with no storage cost and no pipeline | Shared data can't carry this project's own policies, which is acceptable because it's public. A provider's schema change can break downstream views. |
| **Closing prices and dividends:** fetched from Yahoo Finance with yfinance by a Prefect task, landed on the batch stage and loaded like any batch file | The free listing's closes, read in place; a paid listing; a licensed vendor's API; simulated prices offset from real ones; fetching inside Snowflake through an external access integration | The free listing has no dividends, and its only close may be the after-hours price. yfinance needs no key and returns dividends and splits with the prices. As files, prices get the same load audit and replay as every other source. A firm would license them, and trial accounts don't offer external network access. | An unofficial source that can break without notice, which the pipeline handles by failing loudly. Two outside dependencies, Yahoo and the listing, where reading in place would have one. |
| **Trading days:** a holiday file in the repo, which the fetcher, the generators and dbt all read | A calendar package such as `exchange_calendars`; treating an empty response as a holiday | With an outside source, an empty weekday could be a holiday or a close that isn't published yet. The file tells them apart, reads the same in Python and SQL, and doesn't change with a package's version. | Unscheduled closures are added by hand. Until then, such a day looks like missing data, and the flow fails loudly. |
| **Streaming:** Snowpipe Streaming, high-performance architecture, from a Python producer | File-based Snowpipe; the Kafka connector; Openflow | Row-level, low-latency ingestion with no files to manage and no warehouse to run | Without a message broker there's no replay beyond what the producer keeps. In production, Kafka or an Openflow feed would sit in front. |

### Transformation

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Transformations:** dbt, with incremental models for the batch path and Dynamic Tables for the streaming path | Snowflake Dynamic Tables and tasks alone; running dbt inside Snowflake | dbt keeps every transformation as version-controlled SQL with lineage, documentation and tests, which is how many data teams already work. Streaming models are still Dynamic Tables with a one-minute target lag: dbt deploys them, and Snowflake refreshes them, so alerts don't wait for a dbt run. | Another tool to run, outside Snowflake. dbt runs from my machine through Prefect. |
| **LLM enrichment:** incremental dbt models that call AI functions once per new row, with full refresh disabled | AI functions inside Dynamic Tables; AI at query time; streams and tasks | A full rebuild would call the model again for every row. With full refresh disabled, even a forced rebuild can't do that, and stored results are cheap to query. | Rebuilding after a logic change has to be done deliberately, by overriding the setting. A run that fails partway pays for its model calls again on retry. |
| **Data quality:** known problems never reach gold. Silver repairs every one, and a dbt test suite proves it, covering correctness (keys, relationships, accepted values, reconciliation checks and unit tests for calculations) and completeness (a loaded file for every source on every trading day). | Snowflake data metric functions; quarantine tables; warning about problems in gold | One testing framework, versioned with the models it checks. The sources send badly formatted or wrong values, never missing ones, so a rule in silver can repair each problem. Every test on a model that feeds gold is set to error, so if a value gets past the rules, gold doesn't build and keeps its last good data. | Silver can only fix problems someone anticipated. A new format stops gold from updating until a rule is added. Tests run only when dbt runs, so while the streaming flow runs, Prefect also runs `dbt source freshness` on the streaming sources every five minutes. |
| **Prices:** every end-of-day price is the real close from Yahoo Finance. While the stream runs, simulated ticks drive live holdings and alerts. The next morning's flow records the real close, which takes over from the last tick. | One simulated series that carries scripted drops forward and follows real daily changes after them; one merged table with a source column | Valuations, AUM and returns follow the real market, and no simulated drift builds up. A demo covers part of a trading day, so the gap between its last tick and the real close is movement the stream didn't show. | A scripted drop lasts only for its session. An alert can point to a drop the closing prices never show, so drafting keeps the price that triggered it (see [Streaming](#streaming)). |

### AI

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Structured questions:** Cortex Agents with text-to-SQL over a semantic view on gold | Standalone Cortex Analyst; SQL written by an LLM directly | The semantic view defines business terms once, and the agent combines structured answers with search. | Answers are only as good as the semantic view, which has to be maintained as gold changes. |
| **Search:** two Cortex Search services, one over filings with owner's rights and one over redacted client documents (notes, emails, call transcripts, investment policy statements and approved outreach) with policy inheritance | One service with attribute filters; a service per advisor; a service per document type | Each service gets the security model its content needs (see [Why Cortex](#why-cortex)). Client documents all share one, household rows and redacted text, so one index means one policy to verify and one refresh to pay for. The agent filters by document type when a question needs it. | The client documents service depends on a preview feature, with a documented fallback. |
| **AI inputs:** each automated AI task reads its own input view, granted only to that task's service role | Masking alone; `IS_AGENT_ACTIVATED` alone | A view is an allowlist: a new column stays out of prompts until someone adds it. Masking is a denylist, so a new column reaches prompts until it's tagged. | One view per task to maintain |
| **Outreach:** drafted automatically per alert, then edited and submitted by the advisor and approved by the branch manager, through narrow owner's-rights procedures | Drafting on request; sending automatically | A realistic supervision workflow in which no AI text reaches a client unreviewed | One model call per alert, and the most workflow states to build |
| **User surfaces:** Snowflake Intelligence for questions; a Streamlit app on the warehouse runtime for the review queue | Streamlit for everything; Snowflake Intelligence only; the container runtime with restricted caller's rights | Snowflake Intelligence runs as the signed-in user. The review app runs as its owner, but its row access policy still filters by the viewer, through `CURRENT_USER()`. The container runtime needs compute pools, which trial accounts don't support. | Inside the app, a policy can't see the viewer's role, so the app's scope rests on the viewer's mapping and on who may open the app. Two surfaces to maintain. |

### Governance and security

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Column protection:** tag-based masking with automatic sensitive-data classification | A masking policy on each column | Tagging a column protects it, including new columns that classification finds. | It's harder to trace which policy applies to a given column. |
| **Row protection:** filtering keyed on the user through mapping tables. In gold, secure views carry the filter, with a tag-based row access policy on the schema as a second layer. In silver, row access policies sit on the tables. | A role per advisor; filters in the app; policies alone | Scales to any number of advisors without new roles, and the engine enforces it on every access path. Gold's views stay protected even while dbt rebuilds the tables under them (see [Gold](#gold)). | Every query pays for the mapping lookup, and gold has two layers to keep in step. |
| **Roles:** four business roles and five service roles built; the rest documented | Building all thirteen | Enough to show three row scopes, masked and unmasked PII, an approval step, and data only one role can read | Combined roles and the other personas aren't demonstrated. |
| **Stored procedures:** caller's rights by default; owner's-rights procedures only as listed, single-purpose gates | Owner's rights wherever convenient | Calling a procedure never widens access by accident. | The gates need careful review, because they intentionally widen access. |
| **Service credentials:** service users with key-pair authentication, keys referenced from a local `.env` file | Passwords; a secrets manager | Service users can't sign in with passwords, and a secrets manager is more than a demo needs. | Keys on a laptop. Production would keep them in a secrets manager (see [Caveats](#caveats)). |
| **Audit:** an audit view over access and query history, including agent attribution | Logging in the application | Native, and it covers every access path | Usage views lag by up to a few hours. |

### Cost

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Compute:** separate X-Small warehouses for ingestion, transformation, AI, the app and admin work, each with 60-second auto-suspend | One shared warehouse | Cost per workload is visible, and workloads don't compete. | More objects to manage, and suspending a warehouse drops its cache. |
| **Warehouse type:** standard, set explicitly | Adaptive warehouses, which size each query and bill per query | A fixed size and a credit quota per warehouse make the trial's spend easy to predict. Without the setting, this account created adaptive warehouses. | Each query runs at X-Small, even one an adaptive warehouse would have given more compute. |
| **Guardrails:** a resource monitor on each warehouse, plus a budget for serverless and AI spend | Resource monitors alone | Resource monitors cover only warehouses. Snowpipe Streaming, serverless tasks and Cortex need a budget. | A budget warns about spend but doesn't suspend anything on its own. |
| **Attribution:** cost tags on warehouses and objects, query tags in pipelines, and the Cortex usage views | None | Spend can be traced to a layer, a pipeline and an AI feature. | Tags only help if they're applied consistently. |

## Architecture diagram

_TODO_

## Data flow

_TODO_

## Sources and landing

Every source enters Snowflake by one of three paths: batch files, the Marketplace or streaming. Only batch files pass through the landing layer.

Prefect, self-hosted on my machine, schedules everything that happens outside Snowflake: generating the synthetic data, uploading and loading files, running the streaming producer and running dbt. dbt then transforms bronze into silver and gold and runs the test suite (see [Silver](#silver)). In production, Openflow would ideally bring in feeds such as custodian file drops. Here, Prefect simulates them.

| Source | Path | Lands in | When |
|---|---|---|---|
| Custodian files: accounts, daily positions and transactions (CSV) | A Prefect flow generates the files, uploads them to the batch stage and loads them with `COPY INTO` | `BRONZE` | Daily Prefect schedule, after a one-time history backfill |
| CRM extracts: clients, households, beneficiaries, KYC status, advisors and branches (JSON) | Same as custodian files | `BRONZE`, as raw JSON | Daily Prefect schedule, after a one-time history backfill |
| Advisor notes and client emails (JSON) | A Prefect flow generates them with Cortex, writes them to the batch stage as files and loads them like any batch file | `BRONZE`, as raw JSON | History once, then a daily batch |
| Client call transcripts (JSON) | The same way as the notes, as files from a stand-in call recording system | `BRONZE`, as raw JSON | History once, then a daily batch |
| Investment policy statements (PDF) | A Prefect flow generates the PDFs and uploads them to the documents stage | Stay on the stage. AI functions read them in silver. | Once |
| Access mappings (CSV): users, advisor-to-household, advisor-to-branch and associate-to-advisor | Uploaded to a stage in `GOVERNANCE` and loaded by SECURITYADMIN, outside Prefect | `GOVERNANCE` | Once, at setup |
| Company universe and market holidays (CSV) | dbt seeds, version-controlled in the repo | `SILVER` | Once |
| Closing prices, dividends and splits (CSV) | A Prefect task fetches them from Yahoo Finance with yfinance, then they load like custodian files | `BRONZE`, then `PRICES_DAILY` in `SILVER` | Daily Prefect schedule, after a one-time six-month download |
| SEC filings | The Marketplace shared database, declared as dbt sources | Read in place | On the provider's schedule |
| Suspicious-activity flags (CSV) | Same as custodian files, generated from the transactions planted for each pattern | `BRONZE`, then an AML-only table in `SILVER` | Daily Prefect schedule, usually empty, after a one-time history backfill |
| Price ticks and trades | Snowpipe Streaming, from a producer that Prefect starts and stops | `BRONZE` | Continuously during the demo, with `dbt source freshness` every five minutes while it runs (see [Streaming](#streaming)) |

### Why the paths differ

- **Batch files go through landing** so that "the file arrived" is separate from "the data loaded". The original files stay on the stage, so any load can be audited or replayed from source.
- **Market data goes through landing,** though it's public, because it comes from outside Snowflake. As files on the stage, it gets the same load audit and replay as every other source, and the fetcher can be swapped for a licensed source without changing anything downstream.
- **Marketplace data skips landing** because it's already in Snowflake. Copying it would only add storage and a pipeline.
- **Streaming skips landing** because there are no files. Snowpipe Streaming writes rows straight into bronze, which is append-only, so bronze itself is the replayable record.
- **The mappings bypass Prefect and the transform service** because they decide who sees which rows. Whoever can write them can widen an advisor's access, so only the governance owner loads them, and SECURITYADMIN's credentials never sit in the orchestrator.

### Stages

| Stage | Holds | Settings |
|---|---|---|
| `LANDING.BATCH_STAGE` | CSV and JSON batch files, in folders by source, entity and business date, such as `custodian/positions/2026-09-08/` | Internal, with a directory table that refreshes when files arrive |
| `LANDING.DOCS_STAGE` | Investment policy statement PDFs | Internal, with a directory table that refreshes when files arrive, and Snowflake-managed server-side encryption, which `AI_PARSE_DOCUMENT` requires |

There are two file formats: CSV with a header row, and JSON.

### How files get loaded

One Prefect flow runs per business day, taking the business date as its input. It runs at 07:00 Mountain the next morning, once Yahoo Finance has that day's closing prices.

1. It fetches that day's closes and dividends from Yahoo Finance, loads them like any batch file, and records the closes in `PRICES_DAILY`, because the custodian files value positions with them. If the stream ran that day, the real close takes over from the last tick (see [Streaming](#streaming)). If Yahoo doesn't have the closes yet, the flow stops before generating anything, and Prefect retries it every 30 minutes for four hours.
2. It generates that day's files for each batch source.
3. It uploads them to the batch stage as the ingest service.
4. It runs `COPY INTO` for each folder and writes each file's result to the load audit (see [Bronze](#bronze)). A file with errors is skipped whole, never half-loaded, because a partial positions file would misstate AUM.
Steps 1 to 4 run for each business date. Once the last date has loaded, the run builds silver and gold once:

5. It runs `dbt build` on silver, which updates silver and runs its tests. One test checks that every source has a loaded file for every trading day, so if a day's file is missing, the build fails here and gold keeps the last complete day.
6. Only if every silver test passed, it runs `dbt build` on gold, so gold is never built from data that failed a test. A failure at any step fails the flow, and Prefect shows where.

The first run downloads and records the real closes for the 126 trading days of history in one pass, then loads each of those dates, oldest first, and builds silver and gold at the end. After that, a scheduled run brings the data up to the demo's today, loading each date it missed and building once, so a day when my machine was off is filled in on the next run. Silver's incremental models take every new row at once, so one build covers any number of dates.

### Idempotency

Rerunning the flow for any business date leaves bronze free of duplicate files, and leaves silver and gold unchanged.

- **Generation is deterministic.** Each run seeds its random numbers from the business date and the entity, so rerunning a date produces identical files. Notes, emails and call transcripts are the exception, because a model writes them, so the flow doesn't generate a date whose file is already on the stage.
- **Files are never overwritten.** File names include the entity, the business date and a version, such as `positions_2026-09-08_v1.csv.gz`. A correction arrives as a new version, the way custodians resend corrected files, instead of replacing the original. The upload skips files already on the stage.
- **`COPY` skips files it has loaded.** Its load history prevents reloads for 64 days, and the flow never forces a reload. The docs don't say how `COPY` treats a changed file under an existing name, so idempotency doesn't rely on `COPY` alone.
- **Bronze is append-only.** Each row records the file it came from, its row number in that file and when it was loaded. The business date and version are part of the file name.
- **Silver deduplicates.** dbt incremental models merge on business keys, and the latest version of each record wins, so a duplicate file or row collapses to one.
- **Streaming resumes where it stopped.** Every tick and trade has a deterministic ID, the producer resumes each Snowpipe Streaming channel from its last committed offset, and silver deduplicates on the ID.
- **AI runs once per row.** AI enrichment models are incremental with full refresh disabled, so a rerun processes only rows it hasn't seen.

### Access

- **Ingest service:** uploads files to both stages and loads them into bronze.
- **Transform service:** runs dbt, which reads bronze and builds silver and gold.
- **SECURITYADMIN:** uploads the mapping files to its own stage in `GOVERNANCE` and loads them there.
- **Business roles:** no access. Staged files hold raw PII, and masking policies don't apply to files on a stage.

Files stay on the stage after loading, for audit and replay. The trade-off is that raw PII persists in those files. Production would set a retention period and remove files after it.

## Bronze

Bronze keeps every batch and streamed source exactly as it arrived, with a record of where each row came from. Nothing is cleaned, typed or deduplicated here. Every planted problem passes through bronze untouched, and silver fixes it before anything reaches gold (see [Silver](#silver)).

### Tables

| Table | Source | Shape | Written by |
|---|---|---|---|
| `CRM_CLIENTS`, `CRM_HOUSEHOLDS`, `CRM_ADVISORS`, `CRM_BRANCHES` | CRM extract | One `VARIANT` column holding each JSON record | `COPY INTO` |
| `CRM_NOTES` | Advisor notes and client emails | One `VARIANT` column | `COPY INTO` |
| `PHONE_CALLS` | Client call transcripts | One `VARIANT` column | `COPY INTO` |
| `CUSTODIAN_ACCOUNTS`, `CUSTODIAN_POSITIONS`, `CUSTODIAN_TRANSACTIONS` | Custodian files | One text column per file column | `COPY INTO` |
| `COMPLIANCE_FLAGS`, `COMPLIANCE_FLAG_TRANSACTIONS` | Suspicious-activity flags | One text column per file column | `COPY INTO` |
| `YAHOO_PRICES`, `YAHOO_ACTIONS` | Closing prices, dividends and splits | One text column per file column, untagged: public market data | `COPY INTO` |
| `STREAM_TICKS`, `STREAM_TRADES` | Price ticks and trades | Typed columns (see [Streaming](#streaming)) | Snowpipe Streaming |
| `LOAD_AUDIT` | The result of every `COPY` | One row per file per load attempt | The Prefect flow |

Investment policy statements have no bronze table. The PDFs stay on the documents stage, and its directory table records what arrived.

Every batch table also has four columns that record where each row came from:

| Column | Holds | Filled from |
|---|---|---|
| `_FILE_NAME` | The file's full stage path, which includes the source, entity, business date and version | `METADATA$FILENAME` |
| `_FILE_ROW_NUMBER` | The row's position in the file | `METADATA$FILE_ROW_NUMBER` |
| `_FILE_LAST_MODIFIED` | When the file was uploaded | `METADATA$FILE_LAST_MODIFIED` |
| `_LOADED_AT` | When `COPY` started reading the file | `METADATA$START_SCAN_TIME` |

The file name and row number together identify every bronze row, so a test can prove that no file was loaded twice. Silver reads the business date and version from the file name.

### Load audit

For every file a `COPY` touches, the flow writes a row to `LOAD_AUDIT`: the file name, entity, business date, version, status, rows expected, rows loaded, the first error and the Prefect flow-run ID. The first error loses its quoted text, because `COPY` quotes the value it couldn't read, and that can be a client's data.

- **Rejected files.** A file that can't be parsed is skipped whole and recorded as rejected. It stays on the stage where it arrived, the flow fails for that date, and the fix is a corrected version of the file, which loads normally. Nothing is moved or deleted.
- **Truncated files.** `COPY` can't tell that a file is missing rows when it's cut at the end of a line, because the file still parses. (A file cut partway through a line ends in a short row, so it's rejected.) So the flow compares the rows loaded with the rows expected and marks the file failed if they differ. Silver ignores every row from a file the audit doesn't mark as loaded, so a partial positions file can't understate AUM. Here the generator supplies the expected count. A real custodian supplies it in a control file or a trailer record.

### Decisions

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **CSV columns are stored as text** | Typed columns; one `VARIANT` per row | A bad value, such as a date in the wrong format, loads with its row instead of getting the whole file rejected, and silver deals with it where it can be tested. A file is rejected only when it can't be parsed at all. | Numbers in bronze have to be cast before use, and type problems surface one layer later. |
| **CSV columns are matched by header name** (`MATCH_BY_COLUMN_NAME`, with `PARSE_HEADER`) | Matching by position, through a transformation query | If a source reorders its columns, values still land in the right place. Matched by position, they'd land in the wrong columns without any error. Matching by name is also what lets `INCLUDE_METADATA` fill the four file columns. | A row with fewer fields than the header fails its whole file, which is rejected, so one broken row holds back the whole file until a corrected version arrives. Matched by position, the short row could load with empty values instead. A column the table doesn't have is ignored. |
| **JSON loads into one `VARIANT` column**, through a transformation query that adds the file columns | Splitting JSON into columns at load | Nested fields such as beneficiaries, and CRM fields that come and go, load without table changes. | Silver parses every field. A renamed field shows up as nulls, which silver's tests catch. |
| **No schema evolution** | `ENABLE_SCHEMA_EVOLUTION` | A new upstream column can't enter Snowflake before anyone has looked at it. Masking works as a denylist, so a new column with sensitive values would be unprotected until it was tagged. The original file stays on the stage, so the column can be loaded later. | Someone has to notice a new column and add it on purpose. |
| **Append-only by grant** | Append-only by convention | The ingest service can only insert into bronze, and the transform service can only read it. No pipeline role can update, delete or truncate bronze. | A bad load is fixed by loading a corrected version, never by editing rows. Removing rows takes an admin. |
| **Permanent tables with the default one day of Time Travel** | Transient tables; longer Time Travel | Streamed rows exist only in bronze, so they need Fail-safe. One table type for all of bronze keeps the rules simple. | Seven days of Fail-safe storage for batch rows that could be reloaded from the stage, which is negligible at this scale |
| **No clustering keys** | Clustering on business date | Files load in date order, so data is already stored roughly by date and queries filtered by date skip most of it. Bronze holds under a million rows. | Revisit at production volumes. |

### Access

| Role | Access to bronze |
|---|---|
| Ingest service | Inserts into the batch tables and `LOAD_AUDIT`, and writes the streaming tables through Snowpipe Streaming. It can't read them back: the flow takes row counts from each `COPY` result. |
| Transform service | Reads every bronze table |
| Business roles | None |

- **Sensitive columns are tagged in bronze too.** No business role can read bronze, but a mistaken grant or a clone would still show masked values. A JSON column with personal data is masked whole, which is simpler than masking fields inside it.
- **Flags are protected from the moment they land.** Both flags tables carry the same row access policy as the AML-only table in silver: rows are visible only to the AML officer role and the transform service, and never while an agent is running. The ingest service can still load them, because row access policies don't restrict inserts.
- **The load audit shows which days had a flag.** The compliance extract arrives every business day, usually empty, so the file names don't show when a flag was raised, but the audit's row counts do: a flags file with a row loaded was a flag day. Only the transform service and admins read `LOAD_AUDIT`, and both can already read the flags. Any view built on the audit for other roles leaves out the compliance source's row counts.

## Silver

Silver turns bronze into clean, typed tables, one per business entity, which gold and the AI layer build on. Every planted problem is fixed here, so nothing downstream has to know the sources were messy. Apart from the AI-enriched models, silver can be rebuilt from bronze at any time.

Streaming models are covered in [Streaming](#streaming).

### How the models are layered

dbt builds silver in two steps, both in the `SILVER` schema:

1. **Staging views**, one per bronze table, named `STG_<source>_<entity>`. Each one parses JSON, converts text to proper types, cleans formats and combines split columns. Staging views don't join or deduplicate.
2. **Silver tables**, one per entity. They keep the latest version of each record, remove duplicates, line up IDs across sources and keep history.

### Tables

| Table | One row per | Built from | What it adds |
|---|---|---|---|
| `SECURITIES` | Security | Universe seed | Ticker, CIK, name, security type, asset class and sector |
| `BRANCHES`, `ADVISORS`, `HOUSEHOLDS`, `CLIENTS` | Record | CRM | Current values. Deleted records are kept and marked. |
| `CLIENTS_HISTORY`, `HOUSEHOLDS_HISTORY` | Version of a record | Every CRM change in bronze | Risk profile, KYC status and advisor as of any past date |
| `ACCOUNTS` | Account | Custodian accounts | |
| `POSITIONS_DAILY` | Account, security and business date | Custodian positions | Derived price, average cost per share and unrealized gain |
| `TRANSACTIONS` | Transaction | Custodian transactions | Correctly signed amounts and one Mountain Time timestamp |
| `PRICES_DAILY` | Security and business date | Yahoo Finance closes, from bronze | The close every end-of-day valuation uses. Each daily run adds one date and never changes an earlier one (see [Streaming](#streaming)). |
| `FILINGS`, `FILING_CHUNKS` | Filing; passage of filing text | Marketplace | Only the company universe. Risk-factor and MD&A text is split into passages for search. |
| `IPS_TERMS` | Investment policy statement | Documents stage | Fields extracted with `AI_EXTRACT` |
| `IPS_PASSAGES` | Section of an investment policy statement | Documents stage | The latest version of each statement, parsed with `AI_PARSE_DOCUMENT`, split at its section headings and redacted |
| `NOTES` | Note or email | CRM notes | The original text and a redacted copy |
| `CALLS` | Recorded call | Call transcripts | Client, household, advisor, direction, start and length, and the original and redacted transcript |
| `CLIENT_PASSAGES` | Passage of client text | `NOTES`, `CALLS`, `IPS_PASSAGES` and approved outreach from the review queue | Redacted text only, with household, document type and date, for the client documents search |
| `AML_FLAGS`, `AML_FLAG_TRANSACTIONS` | Flag; flagged transaction | Compliance extract | The AML-only row access policy |

Five dbt seeds hold reference data: the company universe with each company's sector, the market holiday calendar, the fee schedule, old tickers mapped to current ones with the dates each mapping applies, and the label variants mapped to standard codes. Seeds load straight into `SILVER`. They're written and reviewed in the repo, so there's no raw copy for bronze to keep.

### Cleaning rules

The sources never omit a value. What they send can be badly formatted, wrong, or split across two columns. Every rule is deterministic and lives in a dbt macro, so the same input always gives the same output.

| Problem | Example in bronze | Rule |
|---|---|---|
| Dates in several formats | `12/07/2026`, `Dec 7, 2026` | Try each known format in turn. The CRM always writes the month first, so no date is ambiguous. |
| Money as formatted text | `$34,677.00` | Strip the dollar sign and separators |
| Wrong signs | A withdrawal sent as `2500.00` | Set the sign from the transaction type |
| Ticker variants | `" aapl"`, `BRK.B`, `FB` | Trim, uppercase, use `-` for share classes, then map old tickers to current ones, using the mapping in effect on the trade date |
| ID variants | `HH45`, `TR20260908000127` | Rebuild the standard form |
| Label variants | `moderate-growth`, `MOD_GROWTH` | Map each label to one code |
| Percentages in several forms | `0.50`, `fifty percent` | Convert to a number from 0 to 100 |
| A value split across two columns | Trade date and Eastern time; office code and account; area code and number | Combine into one Mountain Time timestamp, one account number and one phone number |
| Tax IDs in note and transcript text | `900 12 3456` | `AI_REDACT`, then a pattern pass for formats it might miss |
| Duplicates and restated files | One trade sent twice; a `_v2` positions file | Keep one row per key, from the latest version |
| Closed positions left in the file | A quantity of 0 | Drop the row |

Every timestamp is converted to US Mountain Time (`America/Denver`) and stored with its UTC offset, as `TIMESTAMP_TZ`. Keeping the offset means the hour that repeats when daylight saving ends is never ambiguous.

The full list, with where each problem is planted, is in [docs/specs-data-sources.md](docs/specs-data-sources.md#planted-data-quality-problems).

### How silver proves the data is clean

- **A null means a missed format.** Because the sources never omit a value, a null after cleaning can only mean that no rule matched. A `not_null` test on every cleaned column turns that into a failed build instead of a silent gap.
- **Codes, keys and IDs are checked.** `accepted_values` covers codes, `unique` covers keys, and `relationships` checks that every ID points at a real record.
- **Every day is there.** Each source has a loaded file for every trading day from the start of the history through the latest recorded close, from the load audit. A missing day fails the build.
- **The numbers reconcile.** Each day's positions equal the prior day's plus that day's transactions. Each derived price is within a cent of that day's close. Each statement's target allocation adds up to 100%.
- **Each rule is unit-tested.** A dbt test runs each cleaning macro on one row in every known format, and on formats it must reject, including trade times on each side of a daylight-saving change and the night New York and Denver change an hour apart, and checks the output.

Every one of these tests is set to error. If one fails, gold doesn't build and keeps its last good data.

### Versions, keys and history

- **The latest version wins.** For each key, silver keeps the row from the highest file version, and then the latest load.
- **Only new rows are processed.** Incremental models read bronze rows loaded since their last run and merge them on the business key.
- **Deleted CRM records are kept and marked.** Past positions, notes and audit records still refer to them.
- **CRM history is built from bronze.** The CRM sends only the records that changed each day, with their `updated_at`, and bronze keeps every file, so bronze already holds every version. `CLIENTS_HISTORY` and `HOUSEHOLDS_HISTORY` hold one row per version, valid from its `updated_at` until the next one's, so gold can judge a trade against the risk profile in force when it was made, not today's. A deleted record's last version is closed and marked inactive.

### AI enrichment

Both AI models are incremental with full refresh disabled, so each document is sent to a model once.

- **`IPS_TERMS`.** `AI_EXTRACT` reads each new PDF from the documents stage's directory table. The cleaning rules then standardize the percentages it returns.
- **`IPS_PASSAGES`.** `AI_PARSE_DOCUMENT` reads each new PDF in layout mode, which keeps its headings as markdown. The text is split at those headings, one passage per section, and `AI_REDACT` removes names, account numbers and other personal data. Only the latest version of each household's statement is kept, and the PDF on the stage remains the original.
- **`NOTES`.** `AI_REDACT` replaces personal data in each new note, and a pattern pass catches tax ID formats it might miss. The original text is kept, tagged `UNREDACTED_TEXT`, so only compliance and the transform service can read it. Search indexes only the redacted copy.
- **`CALLS`.** The same for call transcripts: `AI_REDACT` and the pattern pass, with the original tagged `UNREDACTED_TEXT`. A call keeps its client, household, advisor, direction, start time and length as columns, so an advisor can ask what a client said and when, through text-to-SQL as well as search.
- **`CLIENT_PASSAGES`.** Everything the client documents search indexes, in one table: redacted notes and emails, call transcripts, investment policy statement passages, and outreach once a branch manager approves it, redacted the same way. Drafts awaiting review or rejected never reach it. Long text is split so that each passage stays within about 512 tokens, Snowflake's guidance for search. Each passage carries its household, document type and date, so the agent can narrow a search to one household or one kind of document, and look up client names through text-to-SQL under the usual masking. The model is incremental, so the index embeds only new passages.

### Governance

- **Tags are applied on every build.** Each sensitive column is marked in its model's YAML, and a dbt post-hook sets the tag. A test fails the build if a marked column is missing its tag. Automatic classification over silver and gold catches any column nobody marked.
- **Row access policies are on the tables, not only in gold.** Tables with household data carry the household row access policy, and the AML tables carry the AML-only policy. The client documents search inherits its row filtering from `CLIENT_PASSAGES`, so the policy has to be on that table.
- **Business roles have no access to silver.** They reach data through gold and the AI layer. The search owner reads only `CLIENT_PASSAGES` and `FILING_CHUNKS`, so it never touches unredacted text, and the drafting service reads only its input view.

### Decisions

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Staging views, then silver tables** | Cleaning inside each silver model; staging as tables | Each rule lives in one place, tied to one source, and views take no storage. | Views are recomputed each time a silver model reads them, which is cheap at this size. |
| **Rules clean the structured data, not AI** | `AI_CLASSIFY` or `AI_COMPLETE` to standardize values | Rules cost nothing, are deterministic and can be unit-tested. | Each new format needs a new rule. A format nobody anticipated fails the build until someone adds one, so gold can fall a day behind. |
| **Fail the build, don't quarantine** | Quarantine tables; warn and continue | Every planted problem can be repaired, so a row that can't be repaired means a missing rule, not bad data to set aside. Gold never shows a partial picture. | One unrepaired value stops gold from updating at all. |
| **The latest version wins** | The first version wins; keep every version | Custodians send corrections as new versions of a file. | Earlier versions exist only in bronze. |
| **CRM history built from every version in bronze** | dbt snapshots; no history | Suitability is judged against the risk profile in force at the time. Snapshots record only what they see when they run, so they'd have missed the six months of history, which loaded before dbt first ran, and would keep only the last of two changes in a day. Bronze has every version, so the history can be rebuilt at any time. | History is only as good as the CRM's `updated_at`. |
| **Transient tables, except AI results** | Permanent tables throughout | Transient is dbt's default on Snowflake. Silver and gold can be rebuilt from bronze, so Fail-safe would add storage cost without adding protection. AI results are set to permanent, because they could only be rebuilt by paying for the model calls again. | Transient tables keep at most one day of Time Travel and have no Fail-safe. Their data persists between runs like any table's. |
| **Tags set by dbt, checked by a test** | Tag propagation; classification alone | The tag sits next to the column definition and is reapplied on every build. Tag propagation could carry tags from bronze, but a tag on a JSON column could spread to every field extracted from it and mask harmless ones such as risk profile. | The transform service needs permission to apply tags, so it could also remove them. The test and classification are the check on that. |

## Streaming

Two things stream: price ticks and trades. One Python producer, which Prefect starts and stops, writes both into bronze through Snowpipe Streaming's high-performance architecture. Dynamic Tables carry them through silver to gold within about two minutes.

### The price series

Every end-of-day price is a real close from Yahoo Finance. On days the stream runs, simulated ticks fill in the prices between closes.

| Day | End-of-day price | Intraday ticks |
|---|---|---|
| The 126 trading days before the first run | The real close, recorded by the first run | None |
| A later day the stream runs | The real close, recorded by the next morning's flow. Until then, the day's last tick is the latest price. | Every five seconds per security, starting from the previous close |
| A later day the stream doesn't run | The real close, recorded by the next morning's flow | None |

- **The real close takes over from the last tick.** Live ticks can't follow the real close, which isn't known until the market closes and is published later. So until the next morning's flow runs, the day's last tick is the latest price that live holdings and alerts show. The flow then records the real close, and the custodian files, gold and the next session all start from it. The last tick is never written as a close, so nothing built from it has to be rebuilt.
- **Live ticks are a random walk.** Each tick moves by a small random step, sized to the security's recent real day-to-day volatility. The random numbers are seeded by business date and security, so a restarted producer sends exactly the same ticks.
- **Each tick carries the close its walk started from.** The walk starts from the latest close in `PRICES_DAILY`. Usually that's the previous trading day's, but a session held before the previous day's flow has run, such as an evening demo, starts from an older one. The drop alert measures against the close on the tick, so the walk and the alert always start from the same price.
- **Scripted drops** come from scenario files in the repo. Each one names a security, when the drop starts, how far it falls and over how many minutes, for example NVDA down 15% over five minutes. Ticks during a drop carry the scenario's name.
- **A drop lasts only for its session.** The next session starts from the real close, so the drop disappears overnight and the closing prices never show it.
- **Recorded closes never change.** Each daily run adds one date to `PRICES_DAILY` and never rewrites an earlier one. If the provider later revises a close, rerunning an old date still produces identical files.

### The producer

- **Rates.** 101 securities every five seconds is about 1,210 ticks a minute. Trades arrive a few a minute, at the latest tick price, for accounts chosen at random.
- **Business date.** The streaming flow takes a business date, like the daily flow. It defaults to the first trading day after the demo's today: the day the next daily run will load. That day has no recorded close yet and no custodian files, so streamed ticks never contradict a real close and streamed trades are never counted twice. A demo can run at any time of the real day. A later session, before the listing moves on, streams the same business date and continues its walk from where the last session stopped. Tick timestamps are the actual time they were sent.
- **Early closes.** The producer stops at 1:00 p.m. Eastern on an early close, which it reads from the same holiday file as the fetcher.
- **Channels and restarts.** Each table has one channel. Every row carries a sequence number as its offset. After a restart, the producer asks the channel for its last committed offset and resumes from the next row.
- **Planted problems.** One trade is sent twice, and a few trades carry malformed tickers, as in the batch sources (see [Silver](#silver)).

### Bronze tables

`STREAM_TICKS` and `STREAM_TRADES` have typed columns, because the producer's format is fixed: the fields shown in the [data spec](docs/specs-data-sources.md), plus the business date. Ticker stays text, so a malformed one still loads and silver cleans it.

### Dynamic Tables

| Dynamic Table | Layer | What it holds | Target lag |
|---|---|---|---|
| `TICKS` | Silver | Ticks with duplicates removed and timestamps in Mountain Time | Downstream |
| `TRADES_INTRADAY` | Silver | Trades with duplicates removed and tickers cleaned by the same macro as the batch sources | Downstream |
| `LATEST_PRICES` | Silver | The latest tick for each security on the current business date | Downstream |
| `LIVE_HOLDINGS_BASE` | Gold | The last end-of-day positions plus the streamed trades dated after them, valued at the latest price, with each position's weight in its household | One minute |
| `ALERTS_BASE` | Gold | Individual stocks above their household's concentration limit, and holdings down more than 8% from the close on their ticks, each with the price that triggered it | One minute |

- **Only gold sets a time.** The silver Dynamic Tables refresh only when a gold table needs them, so nothing refreshes more often than the alerts require.
- **Streamed trades are counted once.** Live holdings start from the latest end-of-day positions and add only streamed trades with a later business date. Each day's custodian files include that day's streamed trades, so once they load, live holdings move on to the new positions. A session held before the previous day's flow has run still counts the previous day's trades.
- **Alerts trigger drafting.** A stream on `ALERTS_BASE` triggers the drafting task (see [AI layer](#ai-layer)). An alert's ID is its household, security, rule and business date, so a position that crosses its limit twice in a day gets one draft. Drafting keeps the price and close from the first row it sees for each alert, because the next day's close won't show a scripted drop.
- **Dynamic Tables run only during sessions.** With a one-minute lag, the transform warehouse would never suspend. The streaming flow resumes the Dynamic Tables when it starts and suspends them when it stops. Suspending the silver tables also suspends the gold tables built on them.
- **Freshness is checked while streaming.** Every five minutes, the streaming flow runs `dbt source freshness` on the two streaming tables.

### Decisions

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Price history is end-of-day only, built once from real closes** | Simulated ticks for the whole history | Daily valuations need one price a day. Six months of ticks would be about 60 million rows that nothing reads. | There are no intraday prices before the first streamed day. |
| **Every close is real, and the next morning's flow replaces the last tick** | Carrying the simulated price forward and following real daily changes after it; writing the last tick as a provisional close and correcting it later | Valuations, AUM and returns follow the real market, with no simulated drift. The last tick is never written as a close, so no file or table has to be restated. | A scripted drop disappears overnight. An alert can point to a drop the closing prices never show, so drafting keeps the price that triggered it. |
| **Each tick carries the close its walk started from** | Measuring drops against the previous trading day's close in `PRICES_DAILY` | A session can start before the previous day's close is recorded, and a drop must be measured from the price the walk started from. | One more column on every tick. |
| **The silver Dynamic Tables refresh only when gold needs them** | A one-minute lag on every table | Nothing refreshes more often than the alerts require. | Silver's streaming tables can't be queried as current on their own. |
| **Alerts are a Dynamic Table with a stream on it** | Alert logic in the producer; a task on a schedule | The alert rules are SQL next to the data they check, and the stream starts drafting as soon as an alert appears. | If a redeploy rebuilds the alerts table, its stream resets and every open alert looks new. Drafting skips alert IDs it has already handled. |
| **Dynamic Tables are suspended between sessions** | Leaving them running | A one-minute lag would keep a warehouse running all day. | Live holdings and alerts are stale until the next session starts. |

## Gold

Gold holds the business-ready data that people and the agent use. Business roles never read gold tables. Every table sits behind a secure view, and the views are the only gold objects business roles are granted.

### How gold is protected

1. **No grants on tables.** Each gold table is named with a `_BASE` suffix, and business roles hold no privileges on it. Only the secure view in front of it reads it.
2. **The views protect themselves.** Each view filters rows through `GOVERNANCE.ACCESS.MY_HOUSEHOLDS`, a secure view owned by governance that returns the households the current user may see. Each sensitive column is wrapped in the same governance-owned function that its masking policy uses, and the view passes the function the row's `household_id`, so advisor-level values show only for the user's own clients. Because the filter and the masking are part of the view's own definition, the view is protected from the moment it exists, even right after dbt rebuilds the table underneath it and before the table's tags are reapplied.
3. **A tag-based row access policy is a second layer.** A tag on the `GOLD` schema attaches the household row access policy to every table in it that has a `household_id` column, including a table dbt has just rebuilt. The policy reads the same mappings as `MY_HOUSEHOLDS`, so the two layers can't disagree about who sees what. If a table is granted by mistake, or a view is written without its filter, the policy still holds.
4. **Column tags are a second layer for masking.** dbt reapplies the tags after each build, so tag-based masking covers the tables too. The tag's policies pass no household, so they decide by role alone and are coarser than the views: through a table granted by mistake, a producing branch manager would see advisor-level values for the whole branch, not only their own clients. A value can pass through both layers, so each masking function gives the same result whether it's applied once or twice.

dbt creates every gold object. Each view is its own dbt model, built by one macro from its `_BASE` model's YAML as a secure view, so nobody writes a filter or a masking call by hand, and the views appear in dbt's lineage and tests like any model. The transform service can read `MY_HOUSEHOLDS`, which it needs to build the views, but the service itself has no households, so it gets no rows and never sees the mappings.

**Every client table is at household grain or finer.** Each gold table with client data has one row per household or finer, and carries `household_id`. Branch and firm totals are computed when someone asks, from the rows that person may see, so a stored total can't reveal other advisors' numbers. The tag-based policy silently skips a table without a `household_id` column, so a dbt test checks that every client table has one.

### Views

| View | One row per | Holds | Built as |
|---|---|---|---|
| `HOUSEHOLDS` | Household | Advisor, branch, risk profile, concentration limit and where it came from, latest AUM | Table |
| `CLIENTS` | Client | Name, contact details, risk profile and KYC status. Date of birth and tax ID are masked according to role. | Table |
| `ACCOUNTS` | Account | Account number, masked according to role; type; status | Table |
| `HOLDINGS_DAILY` | Account, security and business date | Quantity, end-of-day price, market value, cost basis, unrealized gain, weight in household | Incremental |
| `TRANSACTIONS` | Transaction | Type, security, signed amount, Mountain Time timestamp | Incremental |
| `PERFORMANCE_DAILY` | Household and business date | Market value, net flows, daily return, and returns for the month, quarter and year to date and since the history begins | Incremental |
| `ALLOCATION` | Household and asset class | Actual weight, target weight and drift | Table |
| `FEES` | Household and quarter | AUM at quarter end, fee tier, fee due and fee charged | Table |
| `LIVE_HOLDINGS` | Account and security | Today's holdings at the latest price | Dynamic Table (see [Streaming](#streaming)) |
| `ALERTS` | Household, security, rule and business date | Concentration and price-drop alerts | Dynamic Table (see [Streaming](#streaming)) |
| `SECURITIES`, `PRICES_DAILY` | Security; security and business date | Public reference data, with no row filter | Table |

Filing research, such as new risk language, lives in the `AI` schema (see [AI layer](#ai-layer)).

### Calculations

- **Market value** is quantity times the day's close from `PRICES_DAILY`. Cash is valued at 1.00.
- **Daily return** is the change in market value, minus net flows, divided by the prior day's market value. Net flows are deposits minus withdrawals, treated as arriving at the end of the day. Fees aren't flows, so returns are net of fees. Dividends and interest stay in the account as cash, so they count as return.
- **Period returns** link daily returns: multiply each day's 1 plus return, then subtract 1.
- **Weight** is a position's market value divided by its household's.
- **Concentration** compares each individual stock's weight across all of the household's accounts with the household's limit: from its investment policy statement if there is one, otherwise the firm-wide 10%. A stock over the limit is an alert in `ALERTS`. One account can hold far more of a stock than the household does, and the limit is the household's, so an account-level weight never raises an alert by itself. ETFs are diversified, so they're not held to the single-position limit.
- **Allocation drift** is actual weight minus target, by asset class. The target comes from the investment policy statement if there is one, otherwise from the model portfolio.
- **Fees** are charged quarterly in advance on the household's AUM at the end of the prior quarter, using the tiered schedule. A dbt test checks that each fee charged in the transactions matches the fee due.

### The semantic view

The agent's semantic view (see [AI layer](#ai-layer)) is built on the gold secure views, not the tables. Cortex Agents require the user's role to have SELECT on every object the semantic view reads. Built on the views, it needs no table grants, and every answer passes through the same filter and masking.

### Decisions

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Secure views are the only way into gold** | Granting the tables, protected by policies alone | dbt rebuilds a table by replacing it, which drops the policies and tags attached to it until they're reapplied. A view that carries its own filter and masking is protected from the moment it exists. A secure view also hides its definition and blocks optimizations that could reveal filtered rows. | Two objects for every gold table, and the optimizer can do less with secure views. Neither matters at this size. |
| **The views filter and mask through objects that governance owns** | Writing the filter logic into each view | There's one definition of who sees what, which dbt can't change and the transform service can't read. | Changing an access rule is a governance change, not a dbt change. |
| **A tag-based row access policy on the `GOLD` schema** | Attaching the policy to each table after every build | A tag on the schema covers every table from the moment it's created. | It's in public preview. A table without `household_id` is silently skipped, which the test covers. |
| **Household grain or finer** | Stored branch and firm totals | Every total is computed only from rows the reader may see. | Totals are computed on every question, which is trivial at this size. |
| **Small tables are rebuilt each run; large facts are incremental** | Everything incremental | Rebuilt tables always match silver exactly. | Rebuilt tables are briefly without their column tags, which the views cover. |
| **Time-weighted daily returns, net of fees** | Gross of fees; money-weighted; monthly approximations | Values exist for every day, so linking daily returns is exact as long as flows land at the end of the day. | Flows are assumed to land at the end of the day. |
| **Concentration limits apply to individual stocks only** | Every holding, including ETFs | A bond ETF at 30% of a portfolio is diversified, not concentrated. | ETFs aren't looked through. QQQ holds large weights in a few stocks, so a client can be more concentrated than the alerts show. |

## AI layer

_TODO_

## Governance

Every object that decides who sees what lives in the `GOVERNANCE` database. SYSADMIN creates the database and its schemas, then hands ownership to SECURITYADMIN, which creates everything inside them. dbt, the transform service and SYSADMIN can apply the tags and policies, but can't change or drop them.

| Schema | Holds |
|---|---|
| `TAGS` | The `PII` tag, the `HOUSEHOLD_ROWS` tag on the `GOLD` schema, and the `COST_CENTER` tag on warehouses |
| `POLICIES` | Masking functions, masking policies and row access policies |
| `ACCESS` | The mapping tables, the stage their files arrive on, and `MY_HOUSEHOLDS` |
| `AUDIT` | Views for compliance, showing agent activity and conflicting role grants, and a view of households missing from the mappings, for a dbt test |

### Masking

Every sensitive column carries the `PII` tag, with a value that says what it holds. dbt sets the tag in silver and gold (see [Silver](#silver)), the table definitions set it in bronze, and automatic classification tags any column nobody marked.

| `PII` value | Holds | Transform service | Compliance | AML officer | Advisor | Branch manager | Every other role |
|---|---|---|---|---|---|---|---|
| `TAX_ID` | Tax IDs | Shown | Shown | Shown | Last four digits: `***-**-3456` | `[WITHHELD]` | `[WITHHELD]` |
| `DATE_OF_BIRTH` | Dates of birth | Shown | Shown | Shown | Shown | Null | Null |
| `ACCOUNT_NUMBER` | Account numbers | Shown | Shown | Shown | Shown | `[WITHHELD]` | `[WITHHELD]` |
| `UNREDACTED_TEXT` | The original text of notes, emails and call transcripts | Shown | Shown | `[WITHHELD]` | `[WITHHELD]` | `[WITHHELD]` | `[WITHHELD]` |
| `RAW_RECORD` | Whole JSON records in bronze | Shown | Null | Null | Null | Null | Null |

The Advisor column applies to the advisor's own clients. For any other household, an advisor sees what a branch manager sees.

- **Eight masking policies sit on the `PII` tag**, one per data type, because a tag carries one policy per data type and leaves a tagged column of any other type unmasked. The text, date and JSON policies read the column's tag value and call the matching governance function. The number, float and three timestamp policies fail closed: only the transform service sees the value, and every other role gets null, so a sensitive value stored as an unexpected type is hidden, not shown.
- **The gold views call the same functions** (see [Gold](#gold)), passing the row's household, so the functions can tell the user's own clients from the rest. The policies pass no household and decide by role alone, which makes them the coarser of the two layers. Applying a function to its own output changes nothing, so a value masked by both the view and the table's policy looks the same as a value masked once.
- **Masked text reads `[WITHHELD]`**, so the agent treats it as withheld, not as data. Masked dates are null, because any stand-in date could be mistaken for a real one.
- **Classification is the backstop.** Snowflake's automatic classification scans `SILVER` and `GOLD` and gives what it recognizes, such as tax IDs and dates of birth, the matching `PII` value. It runs on a schedule, so the dbt test that every marked column carries its tag is the first check.

### Row access

`MY_HOUSEHOLDS` is a secure view that returns the households the current user may see, and the scope each one comes from. The masking functions read the advisor scope to find the user's own clients. It looks up `CURRENT_USER()` in the mappings, and a scope applies only when the user's mapping and a role in the session agree:

| Scope | Needs in the mapping | Needs in the session | Households |
|---|---|---|---|
| Advisor | An advisor ID | `ADVISOR` | The advisor's own, as primary or secondary advisor |
| Branch | A branch ID | `BRANCH_MANAGER` | Every household of every advisor in the branch |
| Firm | Person type `compliance` | `COMPLIANCE_OFFICER` | Every household in the mappings, which a dbt test keeps equal to every household (see [Audit](#audit)) |
| AML | Person type `aml_officer` | `AML_OFFICER` | Every household in the mappings, because the AML views read silver tables that carry the household policy |
| Review app | An advisor or branch ID | `REVIEW_APP`, the review app's owner role | The advisor's or the branch's, as above |
| Associate (designed, not built) | An associate ID | `CLIENT_ASSOCIATE` | The households of the advisors they support |

A mistaken role grant or a mistaken mapping row can't widen anyone's access on its own. The review app is the exception: inside it, Snowflake reports the owner's role, not the viewer's, so its scope rests on the viewer's mapping and on who may open the app, which only `ADVISOR` and `BRANCH_MANAGER` can. Its owner role is granted `READ SESSION`, so `CURRENT_USER()` returns the viewer.

Two row access policies use these rules:

| Policy | Attached to | Shows a row when |
|---|---|---|
| `HOUSEHOLD_ROWS` | Silver tables with household data, by a dbt post-hook; the review queue in `APP`; every gold table with `household_id`, through the tag on the `GOLD` schema | The household is in `MY_HOUSEHOLDS`, or the session holds the transform service, search owner or drafting service role |
| `AML_ONLY` | The flags tables in bronze and silver | The session holds the AML officer role and no agent is running, checked with `IS_AGENT_ACTIVATED`, or it holds the transform service role |

- **Service roles see every household, and their grants decide what they read.** The transform service builds every table, the search owner indexes every note, and drafting writes for every advisor. Each one's grants are narrow (see [Roles](#roles)).
- **Only the AML officer reads the flags, and never through an agent.** The flags and the transactions linked to them are exposed through secure views in their own `AML` schema, granted only to `AML_OFFICER`, so no other business role can even see that the views exist. The AML officer has no access to AI features, and the policy checks `IS_AGENT_ACTIVATED` as well. The transform service also sees the flags, and SYSADMIN through it.

### Mappings

| Table | Holds |
|---|---|
| `USER_MAP` | Each demo user's person type and their advisor, associate or branch ID |
| `ADVISOR_HOUSEHOLD` | Each household's primary and secondary advisors |
| `ADVISOR_BRANCH` | Each advisor's branch |
| `ASSOCIATE_ADVISOR` | The advisors each associate supports |

- **Only SECURITYADMIN reads or writes the mappings.** The policies and `MY_HOUSEHOLDS` read them with their owner's privileges. The transform service can query `MY_HOUSEHOLDS`, which it needs to build the gold views, but it has no mapping row, so it gets nothing back.
- **The files arrive on a stage in `GOVERNANCE`, not the batch stage.** The ingest service can write to the batch stage, so a mapping file there could be changed before it loads, widening someone's access.
- **The mappings don't follow the CRM.** They're loaded once, at setup. The generator never moves a household to another advisor, so here the two can't disagree. In production, a reassignment in the CRM would change access only through an approved access request.

### Audit

- **`AUDIT.AGENT_ACTIVITY`** shows what the agent queried and on whose behalf, from access and query history. Compliance can read it. ACCOUNTADMIN grants SECURITYADMIN the Snowflake database roles that read account usage, once.
- **`AUDIT.ROLE_CONFLICTS`** lists any user granted two roles that shouldn't be combined, such as `ADVISOR` and `COMPLIANCE_OFFICER`. It checks grants to users, so SYSADMIN inheriting every role doesn't count as a conflict.
- **`AUDIT.UNMAPPED_HOUSEHOLDS`** lists the households in silver that have no primary advisor in `ADVISOR_HOUSEHOLD`, or whose primary advisor has no branch in `ADVISOR_BRANCH`. Every scope, compliance's included, reaches households through those tables, so a household missing from them would disappear for every business role, and compliance wouldn't know it was gone. A dbt test fails the silver build if the view returns a row.
  - The view belongs to governance because the transform service can't read the mappings. It returns household IDs only.
  - The transform service runs the test and sees every row, because the household policy exempts it. Compliance can't use the view, because the policy would hide exactly the households it lists.
  - It's built with silver, once the households table exists.

### Access to AI features

`CORTEX_USER` and `COPILOT_USER` are revoked from PUBLIC. `CORTEX_USER` is granted only to the roles that call AI features: the transform service, the search owner, the drafting service, and the advisor, branch manager and compliance roles. The AML officer gets none. Which models each role may use is set in the [AI layer](#ai-layer).

### Owner's-rights procedures

Procedures run with caller's rights by default, so calling one never gives a user more access than they already have. Owner's-rights procedures are allowed only as narrow, single-purpose gates. Each one performs a single action, is owned by a role whose privileges cover only that action, and is listed here.

- `submit_draft`: lets an advisor edit and submit an AI-drafted note for one of their own clients, without having write access to the review queue. The submitting advisor is recorded as the author.
- `approve_draft`: lets a branch manager record a decision on an outreach draft from their branch without having write access to the review queue. It rejects the decision if the approver wrote the draft, and it records the decision as a new row, so earlier entries can't be edited.

The review app calls both procedures. They identify the person with `CURRENT_USER()`, never with an argument, so the app can't act on someone else's behalf.

### Decisions

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **A scope needs both the mapping and the role** | The mapping alone; the role alone | Neither a mistaken grant nor a mistaken mapping row widens access on its own. | Each new person needs a role grant from SYSADMIN and a mapping row from SECURITYADMIN. |
| **One `PII` tag with values, and one masking policy per data type** | A tag per kind of data; a policy per column | dbt, the bronze definitions and classification all set the same tag, and its value picks the mask. | Each policy handles every value of its data type, so it grows as values are added. |
| **Service roles are exempt from the household policy** | A separate policy per service; owner's-rights views | Building, indexing and drafting need every household, and grants already limit what each service reads. | A mistaken grant to a service role would expose every household. |
| **Mapping files on a stage that governance owns** | The batch stage | The ingest service can't change who sees what. | One more stage |
| **Masked dates are null** | A stand-in date, such as January 1 of the birth year | A null can't be mistaken for a real date of birth. | The agent can't work out ages for branch managers. |

## Roles

### Built roles and users

| Role | Kind | Users | Default warehouse |
|---|---|---|---|
| `ADVISOR` | Business | `DEMO_ADVISOR_A`, `DEMO_ADVISOR_B` | `APP_WH` |
| `BRANCH_MANAGER` | Business | `DEMO_BRANCH_MANAGER` | `APP_WH` |
| `COMPLIANCE_OFFICER` | Business | `DEMO_COMPLIANCE` | `APP_WH` |
| `AML_OFFICER` | Business | `DEMO_AML_OFFICER` | `APP_WH` |
| `INGEST_SERVICE` | Service | `SVC_INGEST` | `INGEST_WH` |
| `TRANSFORM_SERVICE` | Service | `SVC_TRANSFORM` | `TRANSFORM_WH` |
| `SEARCH_OWNER` | Service | `SVC_SEARCH` | `AI_WH` |
| `DRAFTING_SERVICE` | Service | `SVC_DRAFTING` | `AI_WH` |
| `REVIEW_APP` | Service | None. It owns the review app, and viewers open the app as themselves. | `APP_WH`, the app's query warehouse |

- **Service users** are of type `SERVICE`: they sign in with a key pair only, have no password and hold one role. Each has a default query tag naming its service, so its queries can be traced in the usage views.
- **Demo users** are of type `PERSON` and sign in with a password and MFA. Each holds one role, which is also their default role, because the agent runs with the default role. They have no secondary roles.
- **The admin login** is the account's first user. Its default role is SYSADMIN, with no secondary roles, and it never holds a business or service role directly.

### Who creates what

- **SYSADMIN creates everything and grants access from there:** roles, users, warehouses, databases, schemas, stages, file formats and bronze tables. It owns every schema in `WEALTH`, so it can grant in the managed-access schemas. ACCOUNTADMIN grants it `CREATE ROLE` and `CREATE USER` once.
- **Every custom role is granted to SYSADMIN, for the sake of project setup.** One admin role can then inspect, rebuild or drop anything a service role owns without switching roles. The cost is that the policies check roles with `IS_ROLE_IN_SESSION()`, which counts inherited roles, so SYSADMIN inherits the transform service's exemptions and sees every row and every value unmasked. Demos always run as demo users. In production, business and service roles wouldn't roll up to a role that people use day to day.
- **SECURITYADMIN owns `GOVERNANCE`.** SYSADMIN creates the database and hands it over (see [Governance](#governance)).
- **Service roles own what they build.** The transform service owns the silver, gold, AML and AI models, the search owner owns the two search services, the drafting service owns the drafting task and its stream, and the review app role owns the Streamlit app.
- **ACCOUNTADMIN runs two short scripts**, `01_account.sql` and `07_account_after.sql`, which hold the account-level work: the cross-region inference setting, moving AI access from PUBLIC to the roles that use it, the extra privileges for SYSADMIN (creating roles and users), SECURITYADMIN (applying tags and policies anywhere, reading account usage), the review app role (`READ SESSION`) and the drafting service (`EXECUTE TASK`), the resource monitors and the account budget.
- **ACCOUNTADMIN adds the Marketplace listings**, once, after step 1, and grants access to the roles that read them. It can add a listing whichever privileges the account offers for it, so no other role holds `IMPORT SHARE` or `IMPORT LISTING`. ACCOUNTADMIN owns the shared databases this creates.

### Access

SYSADMIN makes every grant, as the owner of each schema and warehouse. Where the objects don't exist yet, it grants on future objects of that type.

| Role | `LANDING` | `BRONZE` | `SILVER` | `GOLD` | `AML` | `AI` | `APP` | Warehouses |
|---|---|---|---|---|---|---|---|---|
| `INGEST_SERVICE` | Reads and writes both stages | Inserts | — | — | — | — | — | `INGEST_WH` |
| `TRANSFORM_SERVICE` | Reads the documents stage | Reads | Builds | Builds | Builds | Builds | Reads approved outreach in the review queue | `TRANSFORM_WH`, `AI_WH` |
| `SEARCH_OWNER` | — | — | Reads `CLIENT_PASSAGES` and `FILING_CHUNKS` | — | — | Owns the search services | — | `AI_WH` |
| `DRAFTING_SERVICE` | — | — | — | — | — | Reads its input view | Writes drafts to the review queue | `AI_WH` |
| `REVIEW_APP` | — | — | — | — | — | — | Reads the review queue and runs the two review procedures | `APP_WH` |
| `ADVISOR`, `BRANCH_MANAGER`, `COMPLIANCE_OFFICER` | — | — | — | Reads views | — | Uses the agent and search services | Advisors and branch managers open the review app | `APP_WH` |
| `AML_OFFICER` | — | — | — | — | Reads views | — | — | `APP_WH` |

- **"Builds"** means creating tables, views and Dynamic Tables. The transform service runs its AI enrichment models on `AI_WH`, through dbt's per-model warehouse setting, so their cost shows up there.
- **In `GOLD`, business roles get future grants on views only**, so no `_BASE` table is ever covered.
- **SYSADMIN and SECURITYADMIN use `ADMIN_WH`**, so setup and governance work never shows up in a pipeline's costs.

### Designed but not built

The other nine roles in [Who uses it](#who-uses-it) would be built the same way: one role per persona, row scope from the mappings and masking from the `PII` tag. For example, a client service associate gets the associate scope in `MY_HOUSEHOLDS`, and a research analyst gets the filings search and no client data at all.

### Decisions

| Decision | Alternatives considered | Why | Trade-off |
|---|---|---|---|
| **Every custom role rolls up to SYSADMIN** | Keeping business and service roles outside SYSADMIN | For project setup, one admin role can inspect and fix anything without switching roles. | SYSADMIN sees every row and every value unmasked, because the policies count inherited roles. |
| **SYSADMIN also creates roles and users** | USERADMIN creating them | Setup runs as one role, which creates each object and then grants it. | SYSADMIN controls identities as well as data, which makes it the account's most powerful role after ACCOUNTADMIN. |
| **Grants go straight to functional roles** | Database roles as access roles | Nine roles don't need a layer between privileges and roles. | Creating the nine designed roles would repeat grants. Database roles would pay off then. |
| **One role per demo user, with no secondary roles** | Several roles per user; all secondary roles active | The agent runs with the default role, and one role per session keeps access and audit unambiguous. | Combined jobs need composite roles (see [One person, several roles](#one-person-several-roles)). |

## Cost management

_TODO_

## Roadmap

_TODO_
