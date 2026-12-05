# 03 — Project anatomy & ontology

How a dbt + Snowflake project is put together, explained through the actual
files in `BTC/`. Read [00-glossary.md](00-glossary.md) first if a term is new.

---

## 1. The layers of a dbt project

```
┌─────────────────────────────────────────────────────────────────────┐
│ 1. PROJECT        dbt_project.yml — name, paths, defaults, hooks    │
├─────────────────────────────────────────────────────────────────────┤
│ 2. CONNECTION     profiles.yml — account/role/warehouse/schema      │
├─────────────────────────────────────────────────────────────────────┤
│ 3. INPUTS         source.yml (raw) · seeds/ (CSV)                   │
├─────────────────────────────────────────────────────────────────────┤
│ 4. TRANSFORMS     models/stg (clean) → models/marts (business)      │
│                   macros/ (reusable Jinja)                          │
├─────────────────────────────────────────────────────────────────────┤
│ 5. OUTPUTS        tables/views in BTC.BTC_SURANI (or BTC.PROD)      │
│                   snapshots/ (history)                              │
├─────────────────────────────────────────────────────────────────────┤
│ 6. GUARANTEES     schema.yml — tests, contracts, versions, docs     │
├─────────────────────────────────────────────────────────────────────┤
│ 7. CONSUMERS      exposures (dashboards) → BI tools                 │
├─────────────────────────────────────────────────────────────────────┤
│ 8. ARTIFACTS      target/ — manifest, run_results, catalog, compiled│
└─────────────────────────────────────────────────────────────────────┘
```

---

## 2. `dbt_project.yml` — the project contract

| Key | Value here | Why |
| :--- | :--- | :--- |
| `name` | `BTC` | Identity; also the namespace under `models:`. |
| `profile` | `BTC` | Which profile block in `profiles.yml` to use. |
| `model-paths` etc. | conventional folders | Self-documenting layout. |
| `clean-targets` | `target`, `dbt_packages` | What `dbt clean` may delete. |
| `on-run-end` | `{{ log_dbt_run() }}` | Audit every invocation. |
| `models.BTC.marts.+materialized` | `table` | BI needs predictable read latency. |
| `models.BTC.marts.+post-hook` | `comment on table ...` | Self-describing objects in Snowflake. |
| `query-comment` | `"This was run by DBT"`, `append: true` | Find dbt SQL in query history. |
| `flags.require_generic_test_arguments_property` | `true` | Forces `arguments:` syntax in tests. |

### 2.1 Config hierarchy (most specific wins)

```
model file config()            ← highest priority
  ↑
schema.yml `config:` block
  ↑
dbt_project.yml folder config  ← lowest priority
```

Concretely in this repo:

- `dbt_project.yml` says **everything under `models/marts/` is a table** and
  gets a post-hook comment.
- `models/marts/whale_alert_v1.sql` inherits both, because it sets no
  `materialized` of its own.
- `models/stg/stg_btc.sql` sets `materialized='incremental'` in its own
  `config()` block, so the folder default (view) never applies.
- `models/schema.yml` adds `contract.enforced: true` to `whale_alert`.

The `+` prefix in `dbt_project.yml` means "apply to this folder and everything
below it".

### 2.2 Custom schemas (not used here, but know the rule)

If a model sets `+schema: marts`, dbt's default `generate_schema_name` macro
concatenates `<target_schema>_<custom_schema>` → `BTC_SURANI_MARTS`. This repo
does not set custom schemas, so every model lands in the target schema
(`BTC_SURANI` for `dev2`, `PROD` for `prod`).

---

## 3. Models — the heart of the project

A model is one `.sql` file containing a single `SELECT`. dbt wraps it based on
the materialization. `ref()` and `source()` are what create the DAG.

### 3.1 Model inventory

| Model | File | Grain | Materialization | Upstream |
| :--- | :--- | :--- | :--- | :--- |
| `stg_btc` | `models/stg/stg_btc.sql` | 1 row per transaction | incremental / **merge** on `HASH_KEY` | `source('BTC','BTC')` |
| `stg_btc_outputs` | `models/stg/stg_btc_outputs.sql` | 1 row per output | incremental / **delete+insert** on `hash_key` | `stg_btc` |
| `stg_btc_outputs_py` | `models/stg/stg_btc_outputs_py.py` | 1 row per output | **table** (Python) | `stg_btc` |
| `stg_btc_transactions` | `models/stg/stg_btc_transactions.sql` | 1 row per non-coinbase output | **ephemeral** | `stg_btc_outputs` |
| `whale_alert` v1 | `models/marts/whale_alert_v1.sql` | 1 row per address | **table** (folder default) | `stg_btc_transactions` |
| `whale_alert` v2 | `models/marts/whale_alert_v2.sql` | 1 row per address | **table** | `stg_btc_transactions` |
| `whale_alert_top_10` | `models/marts/whale_alert_top_10.sql` | 1 row per address, ≤10 | **table** | `whale_alert` (latest = v1) |

### 3.2 Materialization decision guide

| Materialization | Creates | Use when | Cost profile |
| :--- | :--- | :--- | :--- |
| `view` | `CREATE VIEW` | Cheap logic, always-fresh, small downstream scans. | Query cost every read. |
| `table` | `CREATE TABLE AS` | Expensive logic, BI reads it repeatedly. | Rebuild cost, cheap reads. |
| `incremental` | table + merge/delete+insert/append | Large append-only data. | Cost proportional to new rows. |
| `ephemeral` | nothing (CTE) | Tiny reusable filter/rename. | Re-executed per downstream model. |
| `materialized view` | Snowflake MV | Repeated heavy aggregation, auto-refresh. | Snowflake-managed refresh. |
| `dynamic table` | Snowflake dynamic table | Declarative freshness targets (newer adapter feature). | Warehouse-managed refresh. |

This project uses **table** for marts (BI latency), **incremental** for the
large append-only staging tables, and **ephemeral** for a one-line filter.

### 3.3 Incremental models in detail

```sql
{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='HASH_KEY'
) }}

select '{{ invocation_id }}' as invocation_id, *
from {{ source('BTC', 'BTC') }}

{% if is_incremental() %}
where BLOCK_TIMESTAMP >= (select max(BLOCK_TIMESTAMP) from {{ this }})
{% endif %}
```

| Piece | Meaning |
| :--- | :--- |
| `materialized='incremental'` | Build once, then process only new data. |
| `incremental_strategy='merge'` | `MERGE INTO target USING new_rows ON unique_key` → upsert. |
| `unique_key='HASH_KEY'` | Must be unique **in the target**; else merge is ambiguous. |
| `is_incremental()` | False on first build and on `--full-refresh`. |
| `{{ this }}` | The relation being built (`BTC.BTC_SURANI.STG_BTC`). |
| `>=` watermark | Re-read the boundary block so late rows are upserted. |

Strategies available on Snowflake:

| Strategy | Behaviour | Use when |
| :--- | :--- | :--- |
| `append` | Insert only, no dedupe. | Truly immutable event log. |
| `merge` | Upsert on `unique_key`. | Key is unique per row. |
| `delete+insert` | Delete matching keys, insert batch. | Parent row owns many child rows. |
| `microbatch` | Time-windowed batches (dbt 1.9+). | Very large time-series facts. |

`stg_btc_outputs` **must** use `delete+insert`: one transaction has many
outputs, so `hash_key` repeats; `merge` would keep only one output per
transaction.

### 3.4 Ephemeral models in detail

`stg_btc_transactions` is `materialized='ephemeral'`, so dbt creates **no
object** — it inlines the SQL as a CTE wherever it is `ref()`'d. Benefits: no
storage, no build step. Cost: it runs once per downstream model. Use it only
for tiny, cheap logic (here: one `WHERE is_coinbase = false`).

### 3.5 Python models in detail

`stg_btc_outputs_py.py` is a Python model. dbt runs it on Snowflake's Python
runtime (Snowpark):

```python
def model(dbt, session):
    dbt.config(materialized="table", packages=["pandas", "pyarrow", "simplejson"])
    df = dbt.ref("stg_btc").to_pandas()
    ...
    return df_final
```

- `dbt.ref()` inside Python works like `ref()` in SQL.
- `packages=[...]` declares the Python environment.
- It exists here as a **parity check**: `dbt_utils.equal_rowcount` compares it
  with the SQL flatten, so a bug in either implementation is caught.
- Python models pull data into memory; the SQL version is the production path.

---

## 4. Jinja — the templating layer

| Delimiter | Purpose | Example in this repo |
| :--- | :--- | :--- |
| `{{ ... }}` | Output an expression | `{{ ref('stg_btc') }}` |
| `{% ... %}` | Control flow / statements | `{% if is_incremental() %}` |
| `{# ... #}` | Comment, stripped at compile | header blocks in every model |

Useful context available while compiling:

| Variable | Gives you |
| :--- | :--- |
| `ref('model')` | Relation name + DAG edge |
| `source('src','table')` | Relation name + lineage |
| `this` | Current relation |
| `is_incremental()` | Whether this is an incremental run |
| `target.name` / `target.schema` | Active target |
| `invocation_id` | Unique id of this dbt run |
| `run_started_at` | Timestamp of this run |
| `var('name', default)` | CLI `--vars` value |
| `env_var('NAME', default)` | Environment variable |
| `dbt_version` | Installed dbt version |
| `log(...)` | Write to the dbt log |
| `run_query(...)` | Execute SQL during compilation |

Custom macros get their own namespace (file name), e.g.
`{{ convert_to_usd('w.total_sent') }}` from `macros/btc_utils.sql`. Package
macros are namespaced by package: `{{ dbt_utils.generate_surrogate_key([...]) }}`.

> A macro that returns a value (`{% macro %}` with an expression) is called
> with `{{ }}`. A macro that performs an action (`log_dbt_run`) is called with
> `{% do %}` or as a hook string.

---

## 5. Sources — the boundary with ingestion

`models/source.yml`:

```yaml
sources:
  - name: BTC
    schema: BTC_SCHEMA
    tables:
      - name: BTC
        config:
          freshness:
            warn_after:  {count: 1, period: hour}
            error_after: {count: 3, period: hour}
          loaded_at_field: BLOCK_TIMESTAMP
```

| Field | Meaning |
| :--- | :--- |
| `name: BTC` | Logical source name used in `source('BTC','BTC')`. |
| `schema: BTC_SCHEMA` | Overrides the target schema; `database` falls back to the profile (`BTC`). |
| `freshness` | SLA: warn after 1h, error after 3h without new blocks. |
| `loaded_at_field` | Column used to measure age. |

```powershell
dbt source freshness          # pass / warn / error per source
dbt source freshness --select source:BTC
```

Because a new Bitcoin block arrives roughly every 10 minutes, 1h/3h is a
sensible SLA: a 3h gap means ingestion has stalled.

---

## 6. Seeds — version-controlled reference data

`seeds/btc_usd_max.csv` → table `BTC_USD_MAX` in the target schema.

```yaml
seeds:
  - name: btc_usd_max
    columns:
      - name: event_date
      - name: close_price_usd
```

Rules of thumb:

- Seeds are for **small, slowly-changing reference data** (mappings, price
  tables, country codes). Not for facts.
- `dbt seed` loads them; `dbt seed --full-refresh` reloads after a CSV change
  (type changes require it).
- The CSV is committed, so every environment gets the same reference data.
- `convert_to_usd()` reads today's row from this seed. If today is missing,
  the USD column is `NULL` (not an error).

```sql
SELECT * FROM BTC.BTC_SURANI.BTC_USD_MAX ORDER BY event_date DESC LIMIT 5;
```

---

## 7. Snapshots — history without triggers

`snapshots/snaps.yml` defines `customer_snapshot` over
`CUSTOMERS.CUSTOMERS.CUSTOMER_STATUS`.

| Config | Value | Why |
| :--- | :--- | :--- |
| `unique_key` | `CUSTOMER_ID` | Identity of the entity. |
| `strategy` | `timestamp` | New version only when `updated_at` moves forward. |
| `updated_at` | `LAST_UPDATED` | The change-detection column. |
| `hard_deletes` | `new_record` | Record deletions as a closed version instead of leaving it open. |

dbt adds `dbt_scd_id`, `dbt_updated_at`, `dbt_valid_from`, `dbt_valid_to`.
The "current" version is the row where `dbt_valid_to IS NULL`.

```powershell
dbt snapshot
```

```sql
SELECT * FROM BTC.BTC_SURANI.CUSTOMER_SNAPSHOT
WHERE dbt_valid_to IS NULL;   -- current state
```

---

## 8. Tests — guarantees, not afterthoughts

`models/schema.yml` declares five tests:

| Test | Attached to | Proves |
| :--- | :--- | :--- |
| `not_null` | `stg_btc.HASH_KEY` | No transaction without a key. |
| `unique` | `stg_btc.HASH_KEY` | Merge will not collapse rows. |
| `assert_valid_btc_address` | `whale_alert.output_address` | Only mainnet `1/3/bc1` addresses. |
| `assert_valid_btc_address` | `whale_alert` v2 (inherited) | Same guarantee on v2. |
| `dbt_utils.equal_rowcount` | `stg_btc_outputs` | SQL and Python flatten agree. |

Details and how to write new tests: [06-testing-and-quality.md](06-testing-and-quality.md).

---

## 9. Contracts & versions — safe schema evolution

### 9.1 Contract

```yaml
- name: whale_alert
  config:
    contract:
      enforced: true
  columns:
    - name: output_address
      data_type: string
    - name: total_sent
      data_type: float
```

With `enforced: true`, dbt checks that the model produces exactly these column
names and compatible types, and fails the build otherwise. That converts a
silent breaking change into a loud CI failure.

> Snowflake does not enforce `primary_key` / `foreign_key` / `unique`
> constraints physically; dbt's contract check is about **names and types**.
> Tests remain the tool for data-level guarantees.

### 9.2 Versions

```yaml
- name: whale_alert
  latest_version: 1
  versions:
    - v: 1
      deprecation_date: 2027-09-30
    - v: 2
      columns:
        - include: all
          exclude: [total_sent_usd]
```

- Files: `whale_alert_v1.sql`, `whale_alert_v2.sql`.
- `ref('whale_alert')` → latest version (`v1` today).
- `ref('whale_alert', v=2)` → pinned to v2.
- `dbt run --select whale_alert.v1` → one version; `--select whale_alert` →
  all versions.
- v2 inherits v1's column list via `include: all` + `exclude`, so the versions
  cannot silently drift.
- The dashboard exposure pins `v=1`; promoting v2 later will not break it.
- dbt warns when a reference resolves to a version with a `deprecation_date`.
  That warning is expected in this repo until v1 is retired.

---

## 10. Hooks — code that runs around your models

| Hook | Scope | In this project |
| :--- | :--- | :--- |
| `on-run-start` | Whole command | not used |
| `on-run-end` | Whole command | `{{ log_dbt_run() }}` → inserts into `BTC.AUDIT.DBT_AUDIT` |
| `pre-hook` | One model/seed/snapshot | not used |
| `post-hook` | One model/seed/snapshot | `comment on table {{ this }} is ...` for marts |

Hooks run **in the warehouse**, after (or before) the node's SQL. The audit
hook uses `run_query()` because a hook needs SQL executed, not returned.

Failure semantics: a failing `on-run-end` hook marks the run as errored even if
all models succeeded. That is why the audit table must exist (01 §3.1).

---

## 11. Packages

`packages.yml` pins `dbt-labs/dbt_utils` to **1.4.1** exactly. `dbt deps`
installs it into `dbt_packages/`, and `package-lock.yml` records the resolved
hash so every environment installs the same code.

Why pin: a `^1.4.0` range could silently change a test's behaviour between
two runs of the same commit. Exact pins make builds reproducible.

---

## 12. Exposures — close the lineage loop

```yaml
exposures:
  - name: btc_whale_alerts_dashboard
    type: dashboard
    maturity: high
    depends_on:
      - ref('whale_alert', v=1)
    owner: {name: ..., email: ...}
```

Exposures are **documentation + selection**, not builds. They let you:

```powershell
dbt docs generate     # dashboard appears at the end of the lineage graph
dbt build --select +exposure:btc_whale_alerts_dashboard
```

`+exposure:...` selects everything the dashboard depends on, so you can
rebuild exactly what a report needs.

---

## 13. Artifacts — the metadata dbt leaves behind

| File | Contents | Typical use |
| :--- | :--- | :--- |
| `target/manifest.json` | Every node, config, dependency, doc, test. | State/deferral, CI diffing, docs. |
| `target/run_results.json` | Status + timing per node for the last run. | Dashboards, `dbt retry`, CI reporting. |
| `target/catalog.json` | Column types/statistics read from the warehouse. | Docs site column types. |
| `target/sources.json` | Freshness results. | Monitoring ingestion SLAs. |
| `target/compiled/` | The SQL dbt generated. | Debugging "what actually ran". |
| `target/run/` | Wrapped DDL/DML. | Understanding materialization behaviour. |

CI pattern (build only what changed since production):

```powershell
dbt build --select state:modified+ --defer --state .\prod-manifest
```

`--state` points at a previous `manifest.json`; `--defer` resolves unchanged
upstream models to their production relations instead of rebuilding them.

---

## 14. How a `dbt build` flows through this project

```
1. parse       read dbt_project.yml, schema.yml, source.yml, packages
2. compile     render Jinja → SQL per node, build the DAG
3. seed        load btc_usd_max.csv
4. run         stg_btc → stg_btc_outputs → stg_btc_transactions
               → whale_alert.v1 / .v2 → whale_alert_top_10
5. test        each node's tests immediately after it builds
6. snapshot    customer_snapshot (if selected by `dbt build`)
7. on-run-end  log_dbt_run() inserts one audit row
8. artifacts   write target/manifest.json, run_results.json, ...
```

---

## 15. Design rules this project follows

1. **One model = one grain = one `SELECT`.** No procedural SQL.
2. **Staging is dumb, marts are opinionated.** Casting/flattening in `stg/`,
   business thresholds (`> 10 BTC`) in `marts/`.
3. **Every model is idempotent.** Merge/delete+insert or a full rebuild; never
   "append and hope".
4. **The key is declared, not assumed.** `unique_key` is explicit and tested.
5. **Thresholds are visible.** `output_value > 10` sits next to the
   aggregation, not buried in a macro.
6. **Schema changes are versioned or contracted.** No silent renames.
7. **Lineage is traceable.** `invocation_id` on every row + the audit table.
8. **Reference data is in git.** `btc_usd_max.csv` is a seed, not a manual
   table.
9. **Tests live next to the model.** `schema.yml`, same PR as the change.
10. **Docs are part of the code.** Descriptions in YAML, comments in SQL.

Next: [04-dbt-command-playbook.md](04-dbt-command-playbook.md).
