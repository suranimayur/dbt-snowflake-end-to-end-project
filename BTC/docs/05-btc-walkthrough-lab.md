# 05 — BTC walkthrough lab (zero → hero)

A guided, hands-on lab. Each level has **Goal → Run → Expect → Verify → Why**.
Do them in order; every level ends in a state you can inspect in Snowflake.

Prerequisites: [01 — Snowflake](01-snowflake-zero-to-hero.md) and
[02 — dbt](02-dbt-zero-to-hero.md) completed.

```powershell
cd D:\DBT\dbt-training\BTC
```

> Throughout, `BTC.BTC_SURANI` is the `dev2` target schema. If you use
> `--target prod`, substitute `BTC.PROD`.

---

## Level 0 — Pre-flight

**Goal:** prove the toolchain and connection before touching models.

**Run**

```powershell
dbt --version
dbt debug
dbt deps
```

**Expect**

- `dbt --version` → Core 1.12.x + `snowflake` plugin.
- `dbt debug` → `All checks passed!`
- `dbt deps` → `Installed from <...> dbt-labs/dbt_utils` (or "already installed").

**Verify (Snowflake)**

```sql
SELECT CURRENT_USER(), CURRENT_ROLE(), CURRENT_DATABASE(),
       CURRENT_SCHEMA(), CURRENT_WAREHOUSE();
```

**Why:** 90% of "dbt is broken" is actually "the profile is wrong". `dbt
debug` isolates that before any model runs.

---

## Level 1 — Load the reference data

**Goal:** get `btc_usd_max` into the warehouse, because the USD conversion
macro depends on it.

**Run**

```powershell
dbt seed --select btc_usd_max
```

**Expect**

```
Completed successfully
Done. PASS=1 WARN=0 ERROR=0 SKIP=0 TOTAL=1
```

**Verify**

```sql
SELECT COUNT(*) AS rows, MIN(event_date) AS first_day, MAX(event_date) AS last_day
FROM BTC.BTC_SURANI.BTC_USD_MAX;

-- The macro only finds a price for CURRENT_DATE():
SELECT * FROM BTC.BTC_SURANI.BTC_USD_MAX
WHERE TO_DATE(REPLACE(event_date, ' UTC', '')) = CURRENT_DATE();
```

**Why:** `convert_to_usd()` is a scalar subquery on **today's** row. If that
query returns nothing, `total_sent_usd` is `NULL` — not an error. Knowing this
saves an hour of debugging later.

**If today is missing:** add a row to `seeds/btc_usd_max.csv`, then
`dbt seed --full-refresh --select btc_usd_max`.

---

## Level 2 — First full build

**Goal:** materialize the entire DAG.

**Run**

```powershell
dbt parse
dbt compile
dbt build
```

**Expect** (order matters — this is the DAG)

```
stg_btc ................ incremental
stg_btc_outputs ........ incremental
stg_btc_outputs_py ..... table (Python)
stg_btc_transactions ... ephemeral (no object)
whale_alert.v1 ......... table
whale_alert.v2 ......... table
whale_alert_top_10 ..... table
```

and a final `Done. PASS=<n> WARN=0 ERROR=0 SKIP=0 TOTAL=<n>` where `PASS`
counts models, the seed, the snapshot and tests. A separate `dbt test` shows
`TOTAL=5`.

**Verify**

```sql
-- One row per transaction: rows must equal distinct hashes
SELECT COUNT(*) AS rows, COUNT(DISTINCT HASH_KEY) AS distinct_hashes
FROM BTC.BTC_SURANI.STG_BTC;

-- One row per output
SELECT COUNT(*) AS outputs, COUNT(DISTINCT OUTPUT_ADDRESS) AS addresses
FROM BTC.BTC_SURANI.STG_BTC_OUTPUTS;

-- The mart: biggest whales first
SELECT output_address, total_sent, txn_count, total_sent_usd
FROM BTC.BTC_SURANI.WHALE_ALERT_V1
ORDER BY total_sent DESC
LIMIT 10;

-- The top-10 slice must have at most 10 rows
SELECT COUNT(*) AS rows FROM BTC.BTC_SURANI.WHALE_ALERT_TOP_10;
```

**Why:** this is the whole project in one screen. If `rows != distinct_hashes`
on `stg_btc`, the merge key is wrong. If `WHALE_ALERT_TOP_10` has more than 10
rows, the `qualify` clause was changed.

**Note:** `stg_btc_transactions` is ephemeral — there is deliberately **no**
`STG_BTC_TRANSACTIONS` table in Snowflake. Its SQL is inlined into the whale
models. Confirm with:

```sql
SHOW TABLES LIKE 'STG_BTC_TRANSACTIONS' IN SCHEMA BTC.BTC_SURANI;  -- 0 rows
```

---

## Level 3 — Read the lineage and the compiled SQL

**Goal:** stop treating dbt as a black box.

**Run**

```powershell
# What does the top-10 mart depend on, in build order?
dbt ls --select +whale_alert_top_10

# What is downstream of staging?
dbt ls --select stg_btc+

# What SQL did dbt actually send for the top-10 model?
Get-Content target\compiled\BTC\models\marts\whale_alert_top_10.sql

# What DDL wrapper did dbt use for a table?
Get-Content target\run\BTC\models\marts\whale_alert_top_10.sql
```

**Expect** the compiled top-10 file to show `ref()` already resolved to
`BTC.BTC_SURANI.WHALE_ALERT_V1`, and the run file to show
`create or replace table ... as ( ... )`.

**Verify**

```sql
-- Lineage is also recorded in the warehouse comment on each mart
SELECT GET_DDL('TABLE', 'BTC.BTC_SURANI.WHALE_ALERT_TOP_10');
```

**Why:** `target/compiled` answers "what ran?", `target/run` answers "how was
it wrapped?", and `dbt ls` answers "in what order?". Those three questions
cover most debugging.

---

## Level 4 — Incremental behaviour (the key mental model)

**Goal:** see that a second run is cheap and does not duplicate rows.

**Run**

```powershell
# Snapshot the current state
dbt run --select stg_btc stg_btc_outputs

# Look at the compiled SQL of the incremental run
Get-Content target\compiled\BTC\models\stg\stg_btc.sql

# Run again
dbt run --select stg_btc stg_btc_outputs
```

**Expect** the compiled `stg_btc` to contain:

```sql
where BLOCK_TIMESTAMP >= (select max(BLOCK_TIMESTAMP) from BTC.BTC_SURANI.STG_BTC)
```

On the very first run (empty target) that block is absent; on later runs it is
present. The row count stays stable across runs.

**Verify**

```sql
SELECT COUNT(*) AS rows, COUNT(DISTINCT HASH_KEY) AS distinct_hashes,
       MAX(BLOCK_TIMESTAMP) AS newest
FROM BTC.BTC_SURANI.STG_BTC;
```

Run the query before and after; `rows` and `distinct_hashes` must not grow.

**Why:** `merge` + `>=` watermark is what makes re-runs safe. If you used
`>` you would miss late transactions in the boundary block; if you used
`append` you would duplicate them.

**Optional: force a full rebuild**

```powershell
dbt run --full-refresh --select stg_btc stg_btc_outputs
```

Time it, compare with the incremental run, then re-check the counts.

---

## Level 5 — Versions and contracts

**Goal:** understand how the project ships a breaking schema change safely.

**Run**

```powershell
# Both versions of the versioned model
dbt run --select whale_alert

# Only v2
dbt run --select whale_alert.v2
```

**Verify**

```sql
-- v1 has the USD column
DESCRIBE TABLE BTC.BTC_SURANI.WHALE_ALERT_V1;

-- v2 does not
DESCRIBE TABLE BTC.BTC_SURANI.WHALE_ALERT_V2;

-- The dashboard still gets v1 (it is pinned)
SELECT * FROM BTC.BTC_SURANI.WHALE_ALERT_V1 LIMIT 3;
```

**Expect** `dbt parse` / `dbt run` to warn:

```
Found an unpinned reference to versioned model 'whale_alert' ...
Resolving to latest version: whale_alert.v1
A prerelease version 2 is available...
```

That is correct: `latest_version: 1`, v2 is not promoted yet.

**Break it on purpose (contract):** in a scratch branch, change
`data_type: float` to `data_type: string` for `total_sent` in
`models/schema.yml`, then run `dbt build --select whale_alert`. dbt fails the
build because the model does not match the enforced contract. Revert.

**Why:** the contract turns a breaking change into a failed build in CI
instead of a broken dashboard in production.

---

## Level 6 — Tests: prove the data, not just the SQL

**Goal:** see a test pass, understand what a failing one looks like, and find
the failing rows.

**Run**

```powershell
dbt test
dbt test --select stg_btc
dbt test --select whale_alert,test_type:generic
dbt test --select source:BTC
```

**Expect** `PASS` for all five tests. The custom address test runs against both
v1 and v2.

**See what a test actually is**

```powershell
Get-Content target\compiled\BTC\models\schema.yml\assert_valid_btc_address_whale_alert_v1_output_address.sql
```

It is a `SELECT` that returns **bad rows**. Zero rows = pass.

**See a failure without breaking the project** — run the test's logic manually
with a deliberately bad address:

```sql
SELECT 'not-a-btc-address' AS output_address
WHERE NOT ('not-a-btc-address' LIKE '1%'
        OR 'not-a-btc-address' LIKE '3%'
        OR 'not-a-btc-address' LIKE 'bc1%');
-- returns 1 row -> this is what a failing test looks like
```

**Persist failures for inspection**

```powershell
dbt test --select stg_btc --store-failures
```

```sql
-- dbt writes failures to a schema whose name ends in _DBT_TEST__AUDIT
SHOW SCHEMAS LIKE '%DBT_TEST__AUDIT%' IN DATABASE BTC;
SHOW TABLES  IN SCHEMA BTC.BTC_SURANI_DBT_TEST__AUDIT;
```

**Why:** a test is not a unit test of SQL syntax; it is a data assertion that
runs against the warehouse on every build.

---

## Level 7 — Docs, lineage and the audit trail

**Goal:** make the project explain itself, and confirm every run is logged.

**Run**

```powershell
dbt docs generate
dbt docs serve
```

**Expect** a browser tab at `http://localhost:8080` where you can:

- search `whale_alert` and read its description + column docs;
- open the lineage graph and see
  `BTC.BTC_SCHEMA.BTC → stg_btc → ... → whale_alert_top_10 → dashboard`;
- see tests attached to `HASH_KEY` and `output_address`;
- inspect compiled SQL per model.

**Verify the audit hook**

```sql
SELECT invocation_id, run_started_at, dbt_command,
       target_profile, target_name, dbt_version
FROM BTC.AUDIT.DBT_AUDIT
ORDER BY run_started_at DESC
LIMIT 10;
```

Every `dbt build` / `dbt test` / `dbt docs generate` should have written a row.

**Why:** `on-run-end` + `log_dbt_run()` is how a team answers "who deployed
what, when, against which target?" without reading CI logs.

---

## Level 8 — Operations

**Goal:** run the project the way an on-call engineer does.

### 8.1 Freshness

```powershell
dbt source freshness --select source:BTC
```

```sql
SELECT * FROM BTC.BTC_SURANI.STG_BTC ORDER BY BLOCK_TIMESTAMP DESC LIMIT 1;
```

If the newest block is older than 3 hours, the check errors — that means
ingestion stalled, not dbt.

### 8.2 Retry only what failed

```powershell
dbt build
dbt retry
```

### 8.3 Build only what changed (state + defer)

```powershell
# Pretend target/prod-manifest/manifest.json is the last prod manifest
dbt build --select state:modified+ --defer --state .\prod-manifest
```

### 8.4 Roll back with Snowflake time travel

```sql
-- Inspect the table as of one hour ago
SELECT * FROM BTC.BTC_SURANI.WHALE_ALERT_V1 AT (OFFSET => -3600) LIMIT 10;

-- Clone the schema before a risky full refresh
CREATE SCHEMA BTC.BTC_SURANI_BACKUP CLONE BTC.BTC_SURANI;
```

### 8.5 Suspend compute when done

```sql
ALTER WAREHOUSE COMPUTE_WH SUSPEND;
```

---

## Level 9 — Hero challenges

Do these in a branch; each is a realistic ticket.

1. **Add a `min_whale_btc` variable.** Replace the hard-coded `> 10` in both
   whale models with `{{ var('min_whale_btc', 10) }}`, then run
   `dbt run --select whale_alert --vars '{min_whale_btc: 50}'`. Verify the row
   count drops.
2. **Add a test.** Assert `total_sent >= 10` on `whale_alert` using
   `dbt_utils.expression_is_true` (or a singular test in `tests/`).
3. **Add a model.** `whale_alert_by_block` — one row per `block_number` with
   the number of whale outputs and total BTC. Add docs + a `not_null` test.
4. **Fix the macro's date handling.** `event_date` is text; make
   `convert_to_usd()` robust to a missing today row by falling back to the
   latest available price. Explain the trade-off.
5. **Promote v2.** Set `latest_version: 2`, mark v1 deprecated, rebuild
   `whale_alert_top_10`, and explain which consumers break and why.
6. **Make the Python model cheaper.** Replace `to_pandas()` with a Snowpark
   operation that flattens in the warehouse, keeping the row count identical
   (the `equal_rowcount` test is your referee).
7. **Add a singular test** in `tests/` that fails if any whale address appears
   twice in `whale_alert_top_10`.
8. **CI design.** Write the GitHub Actions workflow that runs
   `dbt build --select state:modified+ --defer` on PRs and
   `dbt source freshness` nightly. Explain where the manifest comes from.

---

## Reset / cleanup

```powershell
# Drop the dbt-built objects and rebuild from scratch
dbt run --full-refresh

# Remove local artifacts (does not touch Snowflake)
dbt clean
```

```sql
-- Remove the parity model's schema objects if you created extra schemas
DROP SCHEMA IF EXISTS BTC.BTC_SURANI_BACKUP;
```

---

## Lab completion checklist

- [ ] I can explain the grain of all seven models.
- [ ] I can prove the merge is idempotent with a SQL count.
- [ ] I know why `stg_btc_outputs` is `delete+insert`, not `merge`.
- [ ] I know why `stg_btc_transactions` has no table in Snowflake.
- [ ] I can show the compiled SQL of any model.
- [ ] I can read a test and explain "bad rows = fail".
- [ ] I can find the audit row for my last run.
- [ ] I can promote/deprecate a version without breaking the dashboard.
- [ ] I can rebuild only the changed subtree with `--defer --state`.

Next: [06-testing-and-quality.md](06-testing-and-quality.md).
