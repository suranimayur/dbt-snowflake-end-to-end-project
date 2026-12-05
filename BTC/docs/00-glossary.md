# 00 — Glossary & ontology

The vocabulary of a dbt + Snowflake project, mapped to concrete objects in
this repository. Read this once and the rest of the playbook reads itself.

"Ontology" here means: **what kinds of things exist, how they relate, and what
each one is responsible for.** Two layers: the platform (Snowflake) and the
transformation framework (dbt).

---

## 1. The big picture

```
                    ┌──────────────────────────────────────────────┐
                    │  SNOWFLAKE (storage + compute + security)    │
                    │                                              │
  ingestion  ──────►│  BTC.BTC_SCHEMA.BTC   (raw, VARIANT OUTPUTS) │
  (outside dbt)     │                                              │
                    └───────────────────┬──────────────────────────┘
                                        │  source()
                    ┌───────────────────▼──────────────────────────┐
                    │  dbt (transformation: the "T" in ELT)        │
                    │                                              │
                    │  stg_btc → stg_btc_outputs → ... → marts     │
                    │  tests · docs · snapshots · seeds · macros   │
                    └───────────────────┬──────────────────────────┘
                                        │  create/merge into
                    ┌───────────────────▼──────────────────────────┐
                    │  BTC.BTC_SURANI.*  (dev)  /  BTC.PROD.* (prod)│
                    │  tables & views queried by BI / analysts      │
                    └──────────────────────────────────────────────┘
```

dbt never loads data. It **compiles Jinja+SQL into Snowflake SQL**, runs it,
and records metadata. Ingestion is somebody else's job.

---

## 2. Snowflake objects

| Object | What it is | In this project |
| :--- | :--- | :--- |
| **Account** | Top-level Snowflake tenant, e.g. `MKNOBGE-MW11651`. | The account dbt connects to. |
| **User** | Login identity. | `SURANI001` (profile `user`). |
| **Role** | Bundle of privileges; the unit of authorization. | Profile uses `ACCOUNTADMIN`; production should use a scoped role (see 01). |
| **Warehouse** | Compute cluster that runs queries (costs credits). | `COMPUTE_WH`, X-Small, auto-suspend. |
| **Database** | Logical container of schemas. | `BTC`. Also `CUSTOMERS`. |
| **Schema** | Namespace inside a database. | `BTC_SCHEMA` (raw), `BTC_SURANI` (dev output), `PROD`, `AUDIT`. |
| **Table / View** | Physical or virtual relation. | `whale_alert_v1`, `stg_btc`, etc. |
| **Stage** | Location for files to load (`@stage`). | Used by ingestion, not by dbt. |
| **File format** | Parsing rules for staged files (CSV/JSON/Parquet). | Relevant for `COPY INTO` (see 01). |
| **Pipe** | Snowpipe: continuous ingestion. | Upstream of the `BTC` source table. |
| **Task / Stream** | Scheduled SQL / CDC. | Alternative to dbt scheduling; not used here. |
| **Tag** | Key/value metadata on objects. | Useful for cost attribution. |
| **Masking policy** | Column-level data protection. | Not used here. |
| **Resource monitor** | Credit-spend guardrail on a warehouse. | Recommended for `COMPUTE_WH` (see 01). |
| **Time travel** | Query/restore historical table states. | Useful to inspect what a dbt run changed. |
| **Zero-copy clone** | Instant copy-on-write table/schema clone. | Great for testing a dbt run against prod data. |
| **Query history** | Every statement, with text and comment. | `INFORMATION_SCHEMA.QUERY_HISTORY` — dbt's `query-comment` shows up here. |

Hierarchy: **account → database → schema → table/view**. Compute and
permissions are orthogonal: **warehouse** = how it runs, **role** = who/what
may run it.

---

## 3. dbt objects (node types)

Every thing dbt builds is a **node** in a graph.

| Node type | Purpose | In this project |
| :--- | :--- | :--- |
| **Source** | Declaration of an existing raw table; enables lineage + freshness. | `models/source.yml` → `BTC.BTC`, `CUSTOMERS.CUSTOMER_STATUS`. |
| **Model** | A `SELECT` that dbt materializes. | `stg_btc`, `stg_btc_outputs`, `stg_btc_outputs_py`, `stg_btc_transactions`, `whale_alert` (v1/v2), `whale_alert_top_10`. |
| **Seed** | Version-controlled CSV loaded as a table. | `seeds/btc_usd_max.csv` → `BTC_USD_MAX`. |
| **Snapshot** | Type-2 history of a mutable source. | `snapshots/snaps.yml` → `customer_snapshot`. |
| **Test (generic)** | Reusable parameterised assertion, applied in YAML. | `not_null`, `unique`, `dbt_utils.equal_rowcount`, custom `assert_valid_btc_address`. |
| **Test (singular)** | One-off SQL assertion in `tests/`. | None yet (folder reserved). |
| **Macro** | Reusable Jinja/SQL function. | `convert_to_usd()`, `log_dbt_run()`. |
| **Analysis** | Compiled-but-not-materialized SQL (ad-hoc). | `analyses/` (empty). |
| **Exposure** | Declares a downstream consumer (dashboard, report, ML). | `btc_whale_alerts_dashboard`. |
| **Metric / semantic model** | Metric definitions for the Semantic Layer. | Not used here. |
| **Docs block** | Reusable Markdown for `{{ doc('...') }}`. | Not used here; descriptions live in `schema.yml`. |
| **Package** | Third-party dbt project. | `dbt-labs/dbt_utils` 1.4.1. |
| **Group** | Ownership boundary for model access. | Not used here. |

Node types that are **not** built: sources, exposures, analyses, docs.

---

## 4. dbt mechanics vocabulary

| Term | Meaning | Where to see it |
| :--- | :--- | :--- |
| **Project** | The folder with `dbt_project.yml`; the unit dbt runs. | `BTC/`. |
| **Profile** | Connection settings (credentials live here, not in the project). | `BTC` profile, target `dev2`. |
| **Target** | A named output inside a profile (`dev`, `dev2`, `prod`). | `dev2` → `BTC.BTC_SURANI`. |
| **Adapter** | Plugin that speaks the warehouse dialect. | `dbt-snowflake`. |
| **`ref()`** | Dependency on another model; resolves the relation name and builds the DAG. | `ref('stg_btc')`. |
| **`source()`** | Dependency on a declared raw table. | `source('BTC','BTC')`. |
| **DAG** | Directed acyclic graph of nodes; dbt runs it in dependency order. | `dbt ls --select +whale_alert_top_10`. |
| **Materialization** | How a model is persisted. | `view`, `table`, `incremental`, `ephemeral`. |
| **Incremental strategy** | How new rows are merged into an incremental table. | `merge` (`stg_btc`), `delete+insert` (`stg_btc_outputs`). |
| **`unique_key`** | Row identity used by incremental strategies and snapshots. | `HASH_KEY`, `hash_key`, `CUSTOMER_ID`. |
| **Watermark** | "Only process rows newer than X" predicate. | `BLOCK_TIMESTAMP >= (select max(...) from {{ this }})`. |
| **`is_incremental()`** | True only when target exists, is incremental, and not `--full-refresh`. | Guards both incremental models. |
| **`{{ this }}`** | The relation currently being built. | Same predicate. |
| **Config hierarchy** | model file > folder in `dbt_project.yml` > project default. | `marts` folder forces `table` + post-hook. |
| **Jinja** | Templating language: `{{ }}` outputs, `{% %}` logic, `{# #}` comments. | Throughout `models/` and `macros/`. |
| **Context** | Variables available while compiling (`ref`, `target`, `var`, `invocation_id`, ...). | `'{{ invocation_id }}'`. |
| **Hook** | SQL that runs around a node or a whole run. | `on-run-end` → `log_dbt_run()`; `post-hook` comment on marts. |
| **Selector** | Expression that chooses nodes (`+model`, `tag:`, `path:`). | See 04. |
| **Contract** | Enforced column names/types for a model. | `whale_alert`, `contract.enforced: true`. |
| **Version** | Multiple implementations of one model name. | `whale_alert` v1 / v2. |
| **Exposure** | Documented downstream consumer. | `btc_whale_alerts_dashboard`. |
| **Artifact** | JSON dbt writes about a run. | `target/manifest.json`, `run_results.json`, `catalog.json`. |
| **State / deferral** | Compare against a previous `manifest.json`; build only what changed. | `--state`, `--defer`. |
| **Partial parsing** | Reuse parse cache for speed. | `target/partial_parse.msgpack`. |

---

## 5. Data-modelling vocabulary

| Term | Meaning | In this project |
| :--- | :--- | :--- |
| **Grain** | What one row represents. Always state it first. | `stg_btc` = 1 tx; `stg_btc_outputs` = 1 output; `whale_alert` = 1 address. |
| **Staging layer** | Cleaning/casting/renaming, 1:1-ish with source. | `models/stg/`. |
| **Marts layer** | Business logic, aggregates, wide tables. | `models/marts/`. |
| **Natural key** | Real-world identifier. | `HASH_KEY` (tx hash), `CUSTOMER_ID`. |
| **Surrogate key** | Generated identifier (`dbt_utils.generate_surrogate_key`). | Not used yet. |
| **Idempotency** | Re-running produces the same result, not duplicates. | Achieved via merge / delete+insert / snapshots. |
| **Upsert** | Insert new keys, update existing ones. | `merge` strategy. |
| **Late-arriving data** | Rows for an older period arriving after the watermark. | Handled by re-reading the boundary block (`>=`) and merging. |
| **SCD Type 2** | Keep every historical version with valid-from/valid-to. | `customer_snapshot` (`dbt_valid_from` / `dbt_valid_to`). |
| **Parity test** | Two implementations must agree. | SQL flatten vs Python flatten via `equal_rowcount`. |

---

## 6. Where each concept lives in this repo

```
BTC/
├── dbt_project.yml            project config, folder-level defaults, hooks,
│                              query-comment, flags
├── packages.yml               dbt_utils dependency (pinned)
├── profiles.yml               NOT in git — connection profile (target dev2)
├── models/
│   ├── source.yml             sources + freshness SLAs
│   ├── schema.yml             descriptions, contract, versions, tests,
│   │                          seed docs, exposure
│   ├── stg/                   staging models (SQL + one Python model)
│   └── marts/                 whale_alert v1/v2 + top-10 slice
├── macros/
│   ├── btc_utils.sql          convert_to_usd()
│   └── log_dbt_run.sql        audit hook (on-run-end)
├── seeds/
│   └── btc_usd_max.csv        daily BTC/USD close prices
├── snapshots/
│   └── snaps.yml              customer_snapshot definition
├── tests/
│   └── generic/
│       └── crypto_utils.sql   assert_valid_btc_address
└── docs/                      this playbook
```

---

## 7. The project's dependency graph

```
source BTC.BTC_SCHEMA.BTC
  │
  └── stg_btc                         [incremental, merge, HASH_KEY]
        ├── stg_btc_outputs           [incremental, delete+insert, hash_key]
        │     └── stg_btc_transactions [ephemeral, is_coinbase = false]
        │           ├── whale_alert v1  [table, contract enforced]
        │           │     └── whale_alert_top_10 [table, latest version]
        │           └── whale_alert v2  [table, prerelease]
        └── stg_btc_outputs_py         [Python table, parity check]
```

Read the arrows as "is used by". `dbt ls --select +whale_alert_top_10`
prints the full ancestry in build order.

---

## 8. Ten sentences to memorise

1. `source()` is for data dbt did **not** create; `ref()` is for data dbt
   **did** create.
2. The **grain** is the contract; everything else is detail.
3. **Staging cleans, marts explain.**
4. `merge` needs a key that is unique **in the target**; `delete+insert` works
   when a parent row owns many child rows.
5. `is_incremental()` is false on the first run and on `--full-refresh` — by
   design.
6. A test is a `SELECT` that returns **bad rows**; zero rows = pass.
7. An enforced **contract** turns a breaking schema change into a failed build
   instead of a broken dashboard.
8. A **version** lets you ship a new schema without breaking pinned consumers.
9. `on-run-end` is how this project audits itself into
   `BTC.AUDIT.DBT_AUDIT`.
10. `dbt build` = seeds + snapshots + models + tests, in DAG order.
