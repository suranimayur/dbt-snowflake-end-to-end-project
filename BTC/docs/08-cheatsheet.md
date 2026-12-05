# 08 — One-page cheat sheet

`cd D:\DBT\dbt-training\BTC` first.

---

## Setup

```powershell
. ..\.venv\Scripts\Activate.ps1        # venv (if dbt not on PATH)
dbt --version                           # core + adapter
dbt debug                               # profile + connection
dbt deps                                # packages.yml
dbt parse                               # Jinja/YAML only
```

```yaml
# ~/.dbt/profiles.yml  (never committed)
BTC:
  target: dev2
  outputs:
    dev2:
      type: snowflake
      account: <ORG>-<ACCOUNT>
      user: <USER>
      private_key_path: "{{ env_var('DBT_PRIVATE_KEY_PATH') }}"
      role: DBT_ROLE
      database: BTC
      schema: BTC_SURANI
      warehouse: COMPUTE_WH
      threads: 3
```

---

## Daily loop

```powershell
dbt build                               # seed+snapshot+run+test, DAG order
dbt run   --select +whale_alert_top_10  # ancestry + the model
dbt test  --select stg_btc              # tests on one model
dbt show  --select whale_alert_top_10 --limit 20
dbt compile --select stg_btc_outputs    # render only
dbt retry                               # re-run last failures
```

```powershell
dbt run --full-refresh --select stg_btc stg_btc_outputs   # rebuild incremental
dbt source freshness --select source:BTC                  # ingestion SLA
dbt snapshot                                              # customer history
dbt docs generate && dbt docs serve                       # lineage + docs
dbt run-operation log_dbt_run                             # audit hook manually
```

---

## Selectors

| Expression | Means |
| :--- | :--- |
| `model` | just that node |
| `+model` | node + ancestors |
| `model+` | node + descendants |
| `@model` | node + descendants + their ancestors |
| `2+model` | up to 2 ancestor levels |
| `path:models/stg` | folder |
| `tag:x` | tag |
| `source:BTC` | source |
| `+exposure:name` | everything an exposure needs |
| `test_type:generic` | generic tests |
| `config.materialized:incremental` | by config |
| `whale_alert.v2` | one version |
| `state:modified+` | changed nodes + downstream (needs `--state`) |

`"a b"` = union, `"a,b"` = intersection, `--exclude` removes.

---

## Flags

`--select/-s` · `--exclude` · `--target/-t` · `--full-refresh` ·
`--vars '{k: v}'` · `--threads N` · `--fail-fast` · `--warn-error` ·
`--store-failures` · `--state <dir>` · `--defer` · `--debug` ·
`--no-partial-parse` · `--profiles-dir` · `--project-dir` · `--limit` (show) ·
`--output json|name|path` (ls)

Exit codes: `0` ok · `1` node failed · `2` dbt could not run.

---

## This project's objects

| Object | Type | Grain |
| :--- | :--- | :--- |
| `BTC.BTC_SCHEMA.BTC` | source table | 1 tx |
| `stg_btc` | incremental / merge | 1 tx |
| `stg_btc_outputs` | incremental / delete+insert | 1 output |
| `stg_btc_outputs_py` | Python table | 1 output (parity) |
| `stg_btc_transactions` | ephemeral | 1 non-coinbase output |
| `whale_alert.v1` | table | 1 address (+ USD) |
| `whale_alert.v2` | table | 1 address (no USD) |
| `whale_alert_top_10` | table | 1 address, ≤10 rows |
| `btc_usd_max` | seed | 1 day |
| `customer_snapshot` | snapshot | 1 version of a customer |

Output schema: `BTC.BTC_SURANI` (`dev2`) / `BTC.PROD` (`prod`).
Audit: `BTC.AUDIT.DBT_AUDIT`.

---

## Snowflake essentials

```sql
-- context
SELECT CURRENT_USER(), CURRENT_ROLE(), CURRENT_DATABASE(),
       CURRENT_SCHEMA(), CURRENT_WAREHOUSE();

-- inventory
SHOW SCHEMAS IN DATABASE BTC;
SHOW TABLES  IN SCHEMA BTC.BTC_SURANI;
DESCRIBE TABLE BTC.BTC_SURANI.WHALE_ALERT_V1;
SELECT GET_DDL('TABLE', 'BTC.BTC_SURANI.WHALE_ALERT_V1');

-- find dbt's SQL
SELECT START_TIME, USER_NAME, EXECUTION_STATUS, QUERY_TEXT
FROM TABLE(BTC.INFORMATION_SCHEMA.QUERY_HISTORY(RESULT_LIMIT => 100))
WHERE QUERY_TEXT ILIKE '%This was run by DBT%'
ORDER BY START_TIME DESC;

-- safety net
SELECT * FROM BTC.BTC_SURANI.WHALE_ALERT_V1 AT (OFFSET => -3600);
CREATE SCHEMA BTC.BTC_SURANI_BACKUP CLONE BTC.BTC_SURANI;
UNDROP TABLE BTC.BTC_SURANI.WHALE_ALERT_V1;

-- cost
ALTER WAREHOUSE COMPUTE_WH SUSPEND;
ALTER WAREHOUSE COMPUTE_WH SET AUTO_SUSPEND = 60;
```

---

## Verification queries

```sql
-- merge did not duplicate
SELECT COUNT(*) AS rows, COUNT(DISTINCT HASH_KEY) AS distinct_hashes
FROM BTC.BTC_SURANI.STG_BTC;

-- one row per output
SELECT COUNT(*) FROM BTC.BTC_SURANI.STG_BTC_OUTPUTS;

-- whales
SELECT output_address, total_sent, txn_count, total_sent_usd
FROM BTC.BTC_SURANI.WHALE_ALERT_V1
ORDER BY total_sent DESC LIMIT 10;

-- top-10 really is ≤ 10
SELECT COUNT(*) FROM BTC.BTC_SURANI.WHALE_ALERT_TOP_10;

-- price row for today
SELECT * FROM BTC.BTC_SURANI.BTC_USD_MAX
WHERE TO_DATE(REPLACE(event_date,' UTC','')) = CURRENT_DATE();

-- audit
SELECT * FROM BTC.AUDIT.DBT_AUDIT ORDER BY RUN_STARTED_AT DESC LIMIT 10;
```

---

## Materialization cheat sheet

| Need | Use |
| :--- | :--- |
| Always fresh, cheap logic | `view` |
| Expensive logic, BI reads often | `table` |
| Large append-only data | `incremental` + `merge` |
| Parent row owns many children | `incremental` + `delete+insert` |
| Tiny reusable filter/rename | `ephemeral` |
| Snowflake-managed refresh | `materialized view` / `dynamic table` |

`is_incremental()` = false on first run and on `--full-refresh`.

---

## Config precedence

```
model config()  >  schema.yml config:  >  dbt_project.yml folder config
```

`+` in `dbt_project.yml` = this folder and below.

---

## Files that matter

| File | Why |
| :--- | :--- |
| `dbt_project.yml` | defaults, hooks, flags, query comment |
| `models/source.yml` | sources + freshness |
| `models/schema.yml` | docs, tests, contract, versions, exposure |
| `macros/btc_utils.sql` | `convert_to_usd()` |
| `macros/log_dbt_run.sql` | audit hook |
| `tests/generic/crypto_utils.sql` | address test |
| `snapshots/snaps.yml` | SCD2 definition |
| `target/compiled/` | the SQL dbt ran |
| `target/run_results.json` | per-node status/timing |

---

## Quick fixes

| Symptom | Fix |
| :--- | :--- |
| profile not found | `$env:DBT_PROFILES_DIR`, `dbt debug --config-dir` |
| JWT invalid | re-register public key, sync clock, check key path |
| insufficient privileges | grants in 01 §4 |
| object does not exist | check source table + `database`/`schema` |
| stale parse | `dbt parse --no-partial-parse` / `dbt clean` |
| duplicate incremental rows | wrong `unique_key` / strategy |
| contract failed | align model columns with `schema.yml` |
| version warning | pin `v=1` or promote v2 |
| on-run-end failed | create `BTC.AUDIT.DBT_AUDIT` |
| USD is NULL | today's seed row missing / session timezone |
| top-10 unsorted | table order is not guaranteed; sort at query time |

Full detail: [07-troubleshooting.md](07-troubleshooting.md).

---

## Ten rules

1. State the grain before writing SQL.
2. `source()` for raw, `ref()` for dbt-built.
3. Staging cleans; marts explain.
4. `merge` needs a unique key; `delete+insert` for one-to-many.
5. Keep `>=` on the incremental watermark.
6. A test returns bad rows; zero = pass.
7. Contract what BI consumes.
8. Version breaking changes; pin consumers.
9. `dbt build` in CI, not `run` then `test`.
10. If it is stale, fix ingestion — not dbt.
