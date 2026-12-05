# 04 — dbt command playbook

Task-oriented reference. Every command is run from `D:\DBT\dbt-training\BTC`
unless stated otherwise.

```powershell
cd D:\DBT\dbt-training\BTC
```

---

## 1. Command map

| Task | Command |
| :--- | :--- |
| Check install | `dbt --version` |
| Check connection/config | `dbt debug` |
| Install packages | `dbt deps` |
| Parse project only (fast) | `dbt parse` |
| Compile SQL, don't run | `dbt compile` |
| Load CSVs | `dbt seed` |
| Build models | `dbt run` |
| Run tests | `dbt test` |
| Build + test in DAG order | `dbt build` |
| Capture history | `dbt snapshot` |
| Check source freshness | `dbt source freshness` |
| Preview a model's rows | `dbt show --select <model>` |
| List nodes | `dbt ls` |
| Run a macro | `dbt run-operation <macro>` |
| Generate docs site | `dbt docs generate` |
| Serve docs locally | `dbt docs serve` |
| Re-run last failed command | `dbt retry` |
| Clone relations from another env | `dbt clone` |
| Delete `target/` + `dbt_packages/` | `dbt clean` |
| Scaffold a new project | `dbt init` |

---

## 2. Node selection (the most important skill)

### 2.1 Operators

| Syntax | Selects |
| :--- | :--- |
| `stg_btc` | Just that node. |
| `+stg_btc` | `stg_btc` **and all ancestors** (upstream). |
| `stg_btc+` | `stg_btc` **and all descendants** (downstream). |
| `2+stg_btc` | Up to 2 levels of ancestors. |
| `stg_btc+2` | Up to 2 levels of descendants. |
| `@stg_btc` | The node, its descendants, **and all ancestors of those descendants**. |
| `path:models/stg` | Everything in a folder. |
| `tag:nightly` | Everything with that tag. |
| `source:BTC` | A declared source. |
| `exposure:btc_whale_alerts_dashboard` | The exposure node itself; add `+` (`+exposure:...`) to select everything it depends on. |
| `test_type:generic` | Only generic tests. |
| `test_name:not_null` | Tests with that name. |
| `config.materialized:incremental` | Everything built incrementally. |
| `state:modified` | Changed vs `--state` manifest. |
| `state:modified+` | Changed nodes and their descendants. |
| `whale_alert.v1` | One version of a versioned model. |
| `whale_alert` | All versions of a versioned model. |

### 2.2 Combining

```powershell
# Union: everything in either set (space separated)
dbt run --select "stg_btc stg_btc_outputs"

# Intersection: only nodes in BOTH sets (comma separated)
dbt run --select "tag:nightly,config.materialized:incremental"

# Exclusion
dbt build --select "path:models" --exclude "whale_alert_top_10"

# Ancestry of a mart (what must exist before it can build)
dbt ls --select +whale_alert_top_10

# The mart plus everything downstream of it
dbt ls --select whale_alert+
```

> Always quote selectors that contain `+`, `,`, `@` or spaces so PowerShell
> does not interpret them.

### 2.3 Recipes for this project

```powershell
# Rebuild only the whale mart and what it needs
dbt build --select +whale_alert_top_10

# Rebuild staging and everything downstream
dbt build --select stg_btc+

# Everything the dashboard depends on
dbt build --select +exposure:btc_whale_alerts_dashboard

# Only the incremental staging models
dbt run --select config.materialized:incremental

# Only the Python parity model
dbt build --select stg_btc_outputs_py

# Only generic tests on whale_alert
dbt test --select whale_alert,test_type:generic

# Only tests on the raw source
dbt test --select source:BTC
```

---

## 3. Flags worth knowing

| Flag | Effect |
| :--- | :--- |
| `--select` / `-s` | Choose nodes. |
| `--exclude` | Remove nodes from the selection. |
| `--target` / `-t` | Use another target from the profile (`dev2`, `prod`). |
| `--full-refresh` | Drop and rebuild incremental models. |
| `--vars '{key: value}'` | Override `var()` values for this run. |
| `--threads N` | Parallelism for this run. |
| `--fail-fast` | Stop at the first failure. |
| `--warn-error` | Treat warnings (including deprecations) as errors. |
| `--store-failures` | Persist failing test rows to the warehouse. |
| `--state <path>` | Compare against a previous `manifest.json`. |
| `--defer` | Resolve unchanged upstreams to their `--state` relations. |
| `--favor-state` | Prefer `--state` relations when a node is ambiguous. |
| `--debug` | Verbose logging (also `--log-level debug`). |
| `--no-partial-parse` | Ignore the parse cache (rules out stale-cache bugs). |
| `--profiles-dir <path>` | Where to find `profiles.yml`. |
| `--project-dir <path>` | Run without `cd`-ing into the project. |
| `--quiet` | Less console output. |
| `--limit N` | Row limit for `dbt show` (default 5). |
| `--output json\|name\|path\|selector` | Output format for `dbt ls`. |

Exit codes (commonly): `0` success, `1` at least one node failed, `2` dbt
itself could not run (bad config, connection, etc.). CI should treat any
non-zero as failure.

---

## 4. Setup & diagnostics

```powershell
dbt --version                 # core + adapter versions
dbt debug                     # profile, connection, select 1
dbt debug --config-dir        # which profiles.yml is used
dbt deps                      # install packages.yml
dbt clean                     # remove target/ and dbt_packages/
dbt parse                     # validate Jinja/YAML without touching the warehouse
dbt compile --select stg_btc  # render SQL; inspect target/compiled/
```

`dbt parse` is the fastest feedback loop when editing Jinja or YAML. It catches
syntax and reference errors without opening a Snowflake connection.

---

## 5. Running models

```powershell
dbt run                                     # all models
dbt run --select stg_btc                    # one model
dbt run --select stg_btc+                   # model + downstream
dbt run --select +whale_alert_top_10        # model + upstream
dbt run --full-refresh --select stg_btc stg_btc_outputs
dbt run --target prod
dbt run --threads 8
dbt run --vars '{min_whale_btc: 50}'        # only if a model uses var()
```

Incremental behaviour:

- First run → full table build.
- Later runs → only rows past the watermark (`BLOCK_TIMESTAMP >= max`).
- `--full-refresh` → drop and rebuild; use after changing the model's column
  list or the incremental logic itself.

> `--full-refresh` is expensive and, on very large tables, can exceed the
> warehouse timeout. Prefer it on staging models during quiet hours.

---

## 6. Testing

```powershell
dbt test                                    # every test
dbt test --select stg_btc                   # tests on one model
dbt test --select whale_alert,test_type:generic
dbt test --select source:BTC
dbt test --store-failures                   # keep failing rows
dbt test --select stg_btc --warn-error      # warnings fail the run
```

`dbt test` returns bad rows; the test passes when zero rows come back. When a
test fails, the console prints the compiled SQL and the failing sample. See
[06-testing-and-quality.md](06-testing-and-quality.md).

---

## 7. Build (the production default)

```powershell
dbt build
```

Equivalent to running seeds, snapshots, models and tests **interleaved in DAG
order**, stopping downstream propagation when something fails. Prefer
`dbt build` over `dbt run && dbt test` because:

- tests run immediately after their model, before dependents build;
- one command, one exit code, one artifact set;
- failures skip only the affected subtree.

Variants:

```powershell
dbt build --select +whale_alert_top_10
dbt build --select state:modified+ --defer --state .\prod-manifest
dbt build --exclude stg_btc_outputs_py      # skip the expensive parity model
dbt build --fail-fast
```

---

## 8. Seeds, snapshots, freshness

```powershell
dbt seed
dbt seed --select btc_usd_max
dbt seed --full-refresh --select btc_usd_max   # after changing the CSV

dbt snapshot
dbt snapshot --select customer_snapshot

dbt source freshness
dbt source freshness --select source:BTC
```

Freshness outcomes: `pass`, `warn` (after 1h), `error` (after 3h) — configured
in `models/source.yml`.

---

## 9. Inspect data without leaving dbt

```powershell
# Preview rows from a model (default 5, use --limit for more)
dbt show --select whale_alert_top_10 --limit 20

# Preview a model's compiled SQL result for the *first* rows only
dbt show --select stg_btc_outputs --limit 3

# Run an ad-hoc query
dbt show --inline "select count(*) as rows from {{ ref('stg_btc') }}"

# List nodes and their paths
dbt ls --select +whale_alert_top_10 --output path
dbt ls --select config.materialized:incremental --output name
```

`dbt show` compiles and executes the query on the warehouse; it does not
materialize anything.

---

## 10. Docs

```powershell
dbt docs generate          # writes target/manifest.json + catalog.json
dbt docs serve             # http://localhost:8080
dbt docs serve --port 8081 --no-browser
```

The site shows: lineage graph (including the exposure), model/column
descriptions from `schema.yml`, tests, compiled SQL, and warehouse column
types from `catalog.json`.

---

## 11. Macros & operations

```powershell
# Execute a macro directly (here: write one audit row)
dbt run-operation log_dbt_run

# Macros with arguments
dbt run-operation some_macro --args '{arg1: value}'
```

`run-operation` is the supported way to run side-effecting macros outside a
model build. This project's `log_dbt_run()` is normally invoked by
`on-run-end`, but running it manually is a quick way to verify the audit table
and grants.

---

## 12. State, deferral and cloning (CI patterns)

```powershell
# 1. Save a manifest from the environment you compare against
dbt parse --target prod          # or download it from the last prod run
# -> target/manifest.json

# 2. Build only what changed, reusing prod tables for unchanged upstreams
dbt build --select state:modified+ --defer --state .\prod-manifest

# 3. Clone prod relations into dev for a realistic test (no data copy)
dbt clone --select state:modified+ --state .\prod-manifest --target dev2
```

`state:modified` compares node checksums (SQL + config) against the state
manifest. `--defer` means "if an upstream did not change, don't rebuild it —
point at the prod relation instead". This is how large projects keep CI fast.

---

## 13. Retry

```powershell
dbt build
# ... one model fails due to a transient warehouse error ...
dbt retry
```

`dbt retry` re-runs exactly the nodes that failed in the last invocation,
using `target/run_results.json`. It does not re-run successful nodes.

---

## 14. Everyday recipes

### 14.1 "I changed one mart"

```powershell
dbt build --select whale_alert_v1 whale_alert_top_10
```

### 14.2 "I changed staging logic; rebuild everything downstream"

```powershell
dbt build --select stg_btc+
```

### 14.3 "The incremental table looks wrong; rebuild it"

```powershell
dbt run --full-refresh --select stg_btc stg_btc_outputs
dbt test  --select stg_btc stg_btc_outputs
```

### 14.4 "Which SQL did dbt send?"

```powershell
dbt compile --select whale_alert_top_10
Get-Content target\compiled\BTC\models\marts\whale_alert_top_10.sql
```

### 14.5 "Why is this test failing?"

```powershell
dbt test --select stg_btc --store-failures
```

Then inspect the stored failures (dbt creates an audit schema whose name ends
in `_DBT_TEST__AUDIT`):

```sql
SHOW SCHEMAS LIKE '%DBT_TEST__AUDIT%' IN DATABASE BTC;
-- then, using the schema name returned above:
SHOW TABLES IN SCHEMA BTC.BTC_SURANI_DBT_TEST__AUDIT;
```

### 14.6 "Is the source still arriving?"

```powershell
dbt source freshness --select source:BTC
```

### 14.7 "Who ran what, and when?"

```sql
SELECT * FROM BTC.AUDIT.DBT_AUDIT ORDER BY RUN_STARTED_AT DESC LIMIT 20;
```

### 14.8 "Add a new model safely"

1. Create `models/marts/<name>.sql` with one `SELECT` and a header comment.
2. `dbt parse` → `dbt compile --select <name>`.
3. Add a `description` and column docs + tests to `models/schema.yml`.
4. `dbt build --select +<name>`.
5. `dbt docs generate` and check the lineage.

### 14.9 "Change the whale threshold"

Edit `where output_value > 10` in `whale_alert_v1.sql` **and**
`whale_alert_v2.sql` (or refactor it into a `var()`), then:

```powershell
dbt build --select whale_alert whale_alert_top_10
```

### 14.10 "Promote v2 to latest"

1. In `models/schema.yml`, set `latest_version: 2`.
2. Move `deprecation_date` onto `v: 1`.
3. `dbt parse` — `whale_alert_top_10` now resolves to v2, so its column list
   changes (`total_sent_usd` disappears).
4. Rebuild `whale_alert_top_10` and update any exposure that needs the USD
   column to pin `v=1`.

---

## 15. CI/CD skeleton

```yaml
# .github/workflows/dbt.yml (illustrative)
name: dbt
on: [pull_request]

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-python@v5
        with: {python-version: '3.12'}
      - run: pip install "dbt-snowflake>=1.12,<2.0"
      - run: dbt deps --project-dir BTC
        env: {DBT_PRIVATE_KEY_PATH: ${{ secrets.DBT_PRIVATE_KEY_PATH }}}
      - run: dbt build --project-dir BTC --select state:modified+ --defer --state ./prod-manifest
      - run: dbt docs generate --project-dir BTC
```

Rules that keep CI honest:

- credentials only from secrets / key-pair, never in the repo;
- `--warn-error` on pull requests if deprecation warnings should block merge;
- publish `target/run_results.json` as an artifact for debugging;
- run `dbt source freshness` on a schedule, not on every PR.

Next: [05-btc-walkthrough-lab.md](05-btc-walkthrough-lab.md).
