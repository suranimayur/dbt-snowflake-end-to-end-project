# 02 — dbt from zero to hero

From "no Python environment" to "I can build, test and document the BTC
project". Assumes you finished [01 — Snowflake](01-snowflake-zero-to-hero.md)
(or already have a working Snowflake account).

---

## 1. What dbt is (and is not)

- dbt is a **SQL compiler + runner + metadata generator**. You write `SELECT`
  statements; dbt wraps them in `CREATE TABLE AS`, `CREATE VIEW AS`, `MERGE`,
  etc., and runs them in dependency order.
- dbt does **not** extract or load data. Ingestion lives outside dbt; dbt reads
  the result through `source()`.
- dbt does **not** store data. Snowflake does.
- dbt's value is in the **DAG**: `ref()` tells dbt what depends on what, so you
  stop maintaining run order by hand.

```
models/*.sql  ──compile──►  Snowflake SQL  ──run──►  tables/views
      │                                                │
      └────────────── manifest.json ◄──────────────────┘
                 (lineage, docs, tests, artifacts)
```

---

## 2. Install dbt

This repository uses **dbt Core 1.12.x** with the **Snowflake adapter**. Pick
one installation style; do not mix them in the same shell.

### 2.1 Option A — the repo's virtual environment (recommended here)

The repository already has `.venv/` at its root:

```powershell
cd D:\DBT\dbt-training

# PowerShell may block activation scripts once; allow for the current user:
Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned

.\.venv\Scripts\Activate.ps1
dbt --version
```

Expected shape:

```
Core:
  - installed: 1.12.6
  - latest:    ...
Plugins:
  - snowflake: 1.12.5 - Up to date!
```

### 2.2 Option B — fresh venv

```powershell
cd D:\DBT\dbt-training
python -m venv .venv
.\.venv\Scripts\Activate.ps1
python -m pip install --upgrade pip
pip install "dbt-snowflake>=1.12,<2.0"
dbt --version
```

### 2.3 Option C — uv (fast, used by some CI setups)

```powershell
uv venv
.\.venv\Scripts\Activate.ps1
uv pip install "dbt-snowflake>=1.12,<2.0"
```

### 2.4 macOS / Linux

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install "dbt-snowflake>=1.12,<2.0"
dbt --version
```

> If `dbt` is not found after activation, the venv's `Scripts/` (Windows) or
> `bin/` (Unix) is not on `PATH`. Re-activate, or call
> `.\.venv\Scripts\dbt.exe` explicitly.

---

## 3. Point dbt at Snowflake

dbt separates **code** (committed) from **credentials** (never committed):

| File | Committed? | Contains |
| :--- | :--- | :--- |
| `dbt_project.yml` | yes | project name, paths, configs, hooks |
| `profiles.yml` | **no** | account, user, key path, role, warehouse, schemas |
| `packages.yml` | yes | package dependencies |
| `package-lock.yml` | yes | resolved package hashes |

The profile must be named `BTC` because `dbt_project.yml` says
`profile: 'BTC'`.

Minimal working profile (see 01 §5 for key-pair setup):

```yaml
BTC:
  target: dev2
  outputs:
    dev2:
      type: snowflake
      account: <ORG>-<ACCOUNT>
      user: <YOUR_USER>
      private_key_path: "{{ env_var('DBT_PRIVATE_KEY_PATH') }}"
      role: DBT_ROLE
      database: BTC
      schema: BTC_SURANI
      warehouse: COMPUTE_WH
      threads: 3
```

Put it in `~/.dbt/profiles.yml`, or in the project folder and tell dbt:

```powershell
$env:DBT_PROFILES_DIR = "D:\DBT\dbt-training\BTC"
```

Check resolution without connecting:

```powershell
dbt debug --config-dir
```

Then the real test:

```powershell
cd D:\DBT\dbt-training\BTC
dbt debug
```

`dbt debug` checks, in order: profile found → YAML valid → adapter installed →
connection opens → `select 1` works. Fix the first failure before moving on.

---

## 4. The project files you will touch

```
BTC/
├── dbt_project.yml     project settings (name, paths, hooks, flags)
├── packages.yml        dbt_utils
├── models/
│   ├── source.yml      raw tables + freshness
│   ├── schema.yml      docs, tests, contracts, versions, exposures
│   ├── stg/            staging models
│   └── marts/          business models
├── macros/             reusable Jinja (convert_to_usd, log_dbt_run)
├── seeds/              btc_usd_max.csv
├── snapshots/          customer_snapshot
├── tests/generic/      assert_valid_btc_address
└── docs/               this playbook
```

Full ontology: [00-glossary.md](00-glossary.md) and
[03-project-anatomy.md](03-project-anatomy.md).

---

## 5. First build — the happy path

Run these in order. Each step is independently verifiable.

```powershell
cd D:\DBT\dbt-training\BTC

# 1. Validate config + connection
dbt debug

# 2. Install packages declared in packages.yml
dbt deps

# 3. Load seeds/btc_usd_max.csv into BTC.BTC_SURANI.BTC_USD_MAX
dbt seed

# 4. Compile everything without running it (catch Jinja/SQL errors fast)
dbt compile

# 5. Build models + tests in DAG order
dbt build

# 6. Generate and serve the docs site
dbt docs generate
dbt docs serve
```

### What `dbt build` actually does

`dbt build` is `seed + snapshot + run + test` interleaved in DAG order:

```
btc_usd_max (seed)
  → stg_btc
  → stg_btc_outputs          (tests on it run before downstream)
  → stg_btc_transactions
  → whale_alert v1 / v2
  → whale_alert_top_10
  → customer_snapshot
  → exposures are metadata only (not built)
```

If a test fails, dbt **skips** the models downstream of it. That is the point:
do not publish a mart built on broken staging data.

### Expected result

```
Completed successfully

Done. PASS=<n> WARN=0 ERROR=0 SKIP=0 TOTAL=<n>
```

`PASS` counts **every executed node**: models, the seed, the snapshot and
tests. A plain `dbt test` run shows the test count only (`TOTAL=5` here).

and models reporting `OK created sql table model ...` or
`OK created sql incremental model ...`.

### If you only want one model

```powershell
dbt run  --select whale_alert_top_10     # this model only
dbt test --select whale_alert_top_10     # tests attached to it
dbt build --select +whale_alert_top_10   # its whole ancestry, then itself
```

---

## 6. What dbt wrote where

| Location | Contents | Commit? |
| :--- | :--- | :--- |
| `BTC/target/compiled/` | The exact SQL dbt sent to Snowflake, per node. | no |
| `BTC/target/run/` | Wrapped DDL/DML actually executed. | no |
| `BTC/target/manifest.json` | Full graph, configs, docs, tests. | no |
| `BTC/target/run_results.json` | Status/timing of every node in the last run. | no |
| `BTC/target/catalog.json` | Column types read back from the warehouse. | no |
| `BTC/logs/dbt.log` | Debug log (`--debug` for more). | no |
| `BTC/dbt_packages/` | Installed packages (`dbt deps`). | no |
| `BTC/state/`, `BTC/state/manifest.json` | Saved manifest for state/deferral. | usually no |

The compiled SQL is the fastest way to answer "what did dbt actually run?":

```powershell
Get-Content BTC\target\compiled\BTC\models\marts\whale_alert_top_10.sql
```

---

## 7. Incremental behaviour (the part that surprises everyone)

`stg_btc` and `stg_btc_outputs` are **incremental**. The very first run is a
full build; later runs only touch new blocks.

```powershell
# First run: builds the whole table
dbt run --select stg_btc stg_btc_outputs

# Second run: only rows with BLOCK_TIMESTAMP >= max(existing)
dbt run --select stg_btc stg_btc_outputs

# Force a rebuild from scratch (drops the incremental benefit)
dbt run --full-refresh --select stg_btc stg_btc_outputs
```

Why it is safe to re-run:

- `stg_btc` uses **merge** on `HASH_KEY` → existing transactions are updated,
  never duplicated.
- `stg_btc_outputs` uses **delete+insert** on `hash_key` → all outputs of a
  re-processed transaction are replaced as a unit (one tx has many outputs, so
  `hash_key` is not unique there).

Verify in Snowflake after each run:

```sql
SELECT COUNT(*) AS rows,
       COUNT(DISTINCT HASH_KEY) AS distinct_hashes,
       MAX(BLOCK_TIMESTAMP) AS newest_block
FROM BTC.BTC_SURANI.STG_BTC;
```

`rows = distinct_hashes` proves the merge did not duplicate transactions.

---

## 8. Environment variables that matter

| Variable | Used by | Purpose |
| :--- | :--- | :--- |
| `DBT_PRIVATE_KEY_PATH` | profile | Path to `rsa_key.p8` (this repo). |
| `DBT_PROFILES_DIR` | dbt CLI | Where to find `profiles.yml`. |
| `DBT_TARGET` | dbt CLI | Default target override. |
| `DBT_LOG_PATH` / `DBT_TARGET_PATH` | dbt CLI | Relocate `logs/` / `target/`. |
| `DBT_SEND_ANONYMOUS_USAGE_STATS` | dbt CLI | Opt out of telemetry. |

dbt also exposes `env_var()` **inside** models, e.g.
`{{ env_var('DBT_PRIVATE_KEY_PATH') }}`. This project uses it in the profile,
not in models — models should stay environment-agnostic.

---

## 9. Common first-day mistakes

| Symptom | Cause | Fix |
| :--- | :--- | :--- |
| `Could not find profile named 'BTC'` | Profile missing or wrong name. | Put it in `~/.dbt/profiles.yml` or set `DBT_PROFILES_DIR`. |
| `Database Error: Object 'BTC.BTC_SCHEMA.BTC' does not exist` | Source table missing / wrong schema. | Create it (01 §3.2) or fix `models/source.yml`. |
| `Insufficient privileges` | Role lacks `CREATE TABLE` / `SELECT`. | Re-run grants (01 §4). |
| `JWT token is invalid` | Public key not registered, wrong user, clock skew. | Re-check 01 §5, sync system clock. |
| `dbt: command not found` | venv not activated. | Activate `.venv` or use the full path. |
| `Compilation Error ... unexpected '}'` | Unbalanced Jinja `{{ }}` / `{% %}`. | `dbt compile --select <model>` shows the file/line. |
| Build passes but table is empty | Source empty or incremental watermark ahead of data. | `dbt run --full-refresh`, check source freshness. |
| `on-run-end` fails the whole run | `BTC.AUDIT.DBT_AUDIT` missing. | Create it (01 §3.1). |

Full list: [07-troubleshooting.md](07-troubleshooting.md).

---

## 10. Zero-to-hero checklist

- [ ] `dbt --version` shows Core + snowflake adapter.
- [ ] `dbt debug` says `All checks passed!`.
- [ ] `dbt deps` installs `dbt_utils` 1.4.1.
- [ ] `dbt seed` creates `BTC_USD_MAX` with today's date present.
- [ ] `dbt build` ends with `ERROR=0` and a non-zero `PASS`.
- [ ] `dbt docs generate` creates `target/manifest.json` and `catalog.json`.
- [ ] I can point at `target/compiled/` and read the SQL dbt ran.
- [ ] I understand why the second `dbt run` is cheaper than the first.
- [ ] I can run `dbt run --full-refresh` deliberately, not accidentally.
- [ ] I know where the audit row for my last run is.

Next: [03-project-anatomy.md](03-project-anatomy.md).
