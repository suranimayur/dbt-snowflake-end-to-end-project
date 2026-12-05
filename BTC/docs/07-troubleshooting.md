# 07 — Troubleshooting

Error → likely cause → fix. Ordered by where in the pipeline the failure
happens: connection → config → sources → compilation → build → tests →
quality → hooks → Python → docs → OS.

**Fast triage order:**

```
dbt debug            → is the connection/config OK?
dbt parse            → is the Jinja/YAML valid?
dbt compile -s <m>   → what SQL is generated?
dbt show -s <m>      → does the query return rows?
logs/dbt.log         → full stack trace (use --debug)
target/compiled/...  → the exact SQL sent to Snowflake
QUERY_HISTORY        → what Snowflake saw
```

---

## 1. Connection & authentication

### `Could not find profile named 'BTC'`

**Cause:** `profiles.yml` is missing, or dbt is not looking where you think.

**Fix**

```powershell
dbt debug --config-dir          # shows the profile search path
$env:DBT_PROFILES_DIR = "D:\DBT\dbt-training\BTC"
dbt debug
```

The profile name must match `profile: 'BTC'` in `dbt_project.yml`.

### `JWT token is invalid` / `Could not connect` / `390144`

**Cause (in order of likelihood):**

1. The public key registered on the Snowflake user does not match the private
   key at `DBT_PRIVATE_KEY_PATH`.
2. The key was registered with the `-----BEGIN/END-----` header or line breaks.
3. The `user:` in the profile is not the user that owns the key.
4. System clock skew (JWT is time-based; keep the machine in sync).
5. The private key is encrypted but `private_key_passphrase` is not set.

**Fix**

```sql
DESCRIBE USER <YOUR_USER>;   -- check RSA_PUBLIC_KEY_FP is populated
```

Re-register the public key body (no headers, no newlines) with
`ALTER USER ... SET RSA_PUBLIC_KEY = '...'`, confirm
`$env:DBT_PRIVATE_KEY_PATH` points at the matching `.p8`, and sync the clock.
See 01 §5.

### `Insufficient privileges` / `Object does not exist or not authorized`

**Cause:** Snowflake deliberately returns the same message for "missing" and
"not allowed". Almost always a grant.

**Fix:** run the grants from 01 §4, then verify as the role:

```sql
USE ROLE DBT_ROLE;
USE WAREHOUSE COMPUTE_WH;
USE DATABASE BTC;
USE SCHEMA BTC.BTC_SCHEMA;
SELECT COUNT(*) FROM BTC.BTC_SCHEMA.BTC;
```

Common gaps: `USAGE` on the warehouse, `CREATE TABLE` on the output schema,
`SELECT` on the source schema, `INSERT` on `BTC.AUDIT.DBT_AUDIT`.

### `No active warehouse selected in the current session`

**Cause:** `warehouse:` missing/typo in the profile, or no `USAGE` grant.

**Fix**

```sql
SHOW WAREHOUSES LIKE 'COMPUTE_WH';
GRANT USAGE ON WAREHOUSE COMPUTE_WH TO ROLE DBT_ROLE;
```

### `Session no longer exists` / token expired

**Cause:** long-running job outlived the session.

**Fix:** re-run; for long builds raise `threads` only if the warehouse can take
it, or split the run into selectors. In CI, do not cache a stale connection.

---

## 2. Configuration & packages

### `dbt found 2 packages named 'dbt_utils'`

**Cause:** the package is declared twice (e.g. `packages.yml` and a hub
dependency), or `dbt_packages/` is stale.

**Fix**

```powershell
dbt clean
dbt deps
```

### `Compilation Error ... depends on a node named 'X' which was not found`

**Cause:** typo in `ref()`/`source()`, a disabled model, or a missing package.

**Fix**

```powershell
dbt ls --select X            # does it exist?
dbt deps                     # are package macros installed?
dbt parse                    # points at the file/line
```

### `dbt deps` fails / network blocked

**Cause:** no access to the package hub or a proxy.

**Fix:** vendor the package, or configure the proxy. `package-lock.yml`
already pins the resolved hash for reproducible installs.

### Changes are ignored ("I edited the file and nothing changed")

**Cause:** stale partial-parse cache.

**Fix**

```powershell
dbt parse --no-partial-parse
# or
dbt clean && dbt deps
```

`Unable to do partial parsing because config changed` in the log is harmless.

---

## 3. Sources & data availability

### `Database Error: Object 'BTC.BTC_SCHEMA.BTC' does not exist`

**Cause:** source table missing, or the `database`/`schema` resolve differently
than expected.

**Fix**

```sql
SHOW TABLES IN SCHEMA BTC.BTC_SCHEMA;
```

`models/source.yml` sets `schema: BTC_SCHEMA` and inherits `database` from the
profile. With `--target prod` the database is still `BTC`; with a different
profile it may not be.

### Source freshness = `ERROR`

**Cause:** ingestion stalled (no new block for > 3h). This is **not** a dbt
bug.

**Fix:** check the loader/pipe; then:

```powershell
dbt source freshness --select source:BTC
```

Do not "fix" it by rebuilding models — that does not create source data.

### Build succeeds but the mart is empty

**Cause (in order):**

1. Source table empty.
2. Incremental watermark is ahead of the data (e.g. clock/timezone issue, or a
   bad row with a future timestamp).
3. The `> 10` filter excludes everything.

**Fix**

```sql
SELECT COUNT(*), MIN(BLOCK_TIMESTAMP), MAX(BLOCK_TIMESTAMP)
FROM BTC.BTC_SURANI.STG_BTC;

SELECT COUNT(*) FROM BTC.BTC_SURANI.STG_BTC_OUTPUTS WHERE OUTPUT_VALUE > 10;
```

```powershell
dbt run --full-refresh --select stg_btc stg_btc_outputs
```

---

## 4. Compilation & SQL

### `Compilation Error ... unexpected '}'` / `expected token 'end of statement block'`

**Cause:** unbalanced `{{ }}`, `{% %}`, or a missing `{% endif %}`.

**Fix:** `dbt compile --select <model>` prints the file and line. Count the
blocks; remember `{# ... #}` is a comment and `--` is SQL, not Jinja.

### `invalid identifier 'OUTPUT_VALUE'`

**Cause:** the column does not exist at that point in the query (wrong CTE,
case mismatch, or a renamed column).

**Fix:** inspect the compiled SQL and the upstream relation:

```powershell
Get-Content target\compiled\BTC\models\stg\stg_btc_outputs.sql
```

```sql
DESCRIBE TABLE BTC.BTC_SURANI.STG_BTC_OUTPUTS;
```

Snowflake folds unquoted identifiers to upper case. `hash_key` and `HASH_KEY`
are the same identifier; `"hash_key"` (quoted) is not.

### `SQL compilation error: ... QUALIFY`

**Cause:** `QUALIFY` is Snowflake-specific (also supported by some other
warehouses). It is used in `whale_alert_top_10`.

**Fix:** keep the project on Snowflake, or rewrite as a subquery with
`row_number()` and filter outside.

### `LATERAL FLATTEN` returns no rows

**Cause:** `OUTPUTS` is NULL, not an array, or every element lacks `address`
(the model filters those out).

**Fix**

```sql
SELECT HASH_KEY, TYPEOF(OUTPUTS), ARRAY_SIZE(OUTPUTS)
FROM BTC.BTC_SCHEMA.BTC
WHERE OUTPUTS IS NOT NULL
LIMIT 5;
```

---

## 5. Incremental models

### Duplicate rows after a re-run

**Cause:** the `unique_key` is not unique in the target (e.g. using `merge` on
a key that repeats per output), or the key casing does not match.

**Fix:** `stg_btc` → `merge` on `HASH_KEY`; `stg_btc_outputs` →
`delete+insert` on `hash_key`. Verify:

```sql
SELECT HASH_KEY, COUNT(*) FROM BTC.BTC_SURANI.STG_BTC
GROUP BY 1 HAVING COUNT(*) > 1;
```

Zero rows expected. The `unique` test on `HASH_KEY` catches this in CI.

### `Delete+insert requires a unique_key`

**Cause:** `incremental_strategy='delete+insert'` without `unique_key`.

**Fix:** add `unique_key` to the config.

### `--full-refresh` did not pick up a new column

**Cause:** the model's compiled column list changed but the target table still
has the old shape, and the run was not actually a full refresh (typo in the
selector, or the model is not incremental).

**Fix**

```powershell
dbt run --full-refresh --select stg_btc_outputs
dbt ls --select config.materialized:incremental   # confirm what is incremental
```

### The incremental run processes everything

**Cause:** `is_incremental()` is false on the first run, after
`--full-refresh`, or when the target does not exist. Also check the watermark
subquery returns NULL (empty target).

**Fix:** expected on first run. Confirm the compiled SQL includes the
`where BLOCK_TIMESTAMP >= ...` block on the second run.

### Late-arriving rows are missing

**Cause:** using `>` instead of `>=` on the watermark, or a merge key that does
not identify the row.

**Fix:** keep `>=` (this project does) so the boundary block is re-read and
upserted.

---

## 6. Tests

### A test fails but the data "looks fine"

**Cause:** the test is asserting an invariant you did not expect (e.g.
`unique` on a column that repeats by design).

**Fix:** read the compiled test SQL, then the failing rows:

```powershell
Get-Content target\compiled\BTC\models\schema.yml\unique_stg_btc_HASH_KEY.sql
```

```powershell
dbt test --select stg_btc --store-failures
```

### `dbt_utils.equal_rowcount` fails

**Cause:** SQL flatten and Python flatten disagree — a filter changed in one
of them (e.g. `address is not null` removed, or a different explode
behaviour).

**Fix:** compare the two models' filters, then:

```sql
SELECT COUNT(*) FROM BTC.BTC_SURANI.STG_BTC_OUTPUTS;
SELECT COUNT(*) FROM BTC.BTC_SURANI.STG_BTC_OUTPUTS_PY;
```

### `assert_valid_btc_address` fails on testnet data

**Cause:** the test intentionally accepts only mainnet `1/3/bc1` prefixes.
Testnet addresses (`m`, `n`, `2`, `tb1`) fail by design.

**Fix:** if testnet must be supported, extend the test predicate and document
it; do not silently delete the test.

### A test passes when it should fail

**Cause:** the query returns zero rows because of a filter, a NULL comparison,
or `where 1=0`.

**Fix:** prove the test can fail by running its predicate against a known-bad
literal (see 05 Level 6). A test that cannot fail is worse than no test.

---

## 7. Contracts & versions

### `This model has an enforced contract that failed`

Possible messages and fixes:

| Message | Cause | Fix |
| :--- | :--- | :--- |
| `Column 'X' not found in model` | Column renamed/removed but still declared. | Update the model or `schema.yml`. |
| `Unexpected column 'Y' in model` | Model selects a column not in the contract. | Add it to `schema.yml` or remove it. |
| `data type mismatch` | Declared `data_type` differs from the SQL type. | Align them (Snowflake `FLOAT` for `float`, `VARCHAR` for `string`). |

Remember: Snowflake does not enforce `primary_key`/`foreign_key`/`unique`
constraints physically. Contracts check names/types; tests check values.

### `Found an unpinned reference to versioned model 'whale_alert'`

**Cause:** `ref('whale_alert')` with more than one version defined. dbt warns
and resolves to `latest_version` (currently 1).

**Fix:** this is expected in this repo. To silence it, either pin
`ref('whale_alert', v=1)` or promote v2 and retire v1. Do not disable the
warning globally.

### `Found a reference to whale_alert.v1, which is slated for deprecation`

**Cause:** v1 has `deprecation_date: 2027-09-30` and is still the latest.

**Fix:** plan the migration (04 §14.10) or extend the date. Use
`--warn-error` in CI only when you intend to block on it.

### `dbt run --select whale_alert.v2` builds nothing

**Cause:** version selector syntax or the version is disabled.

**Fix**

```powershell
dbt ls --select whale_alert          # shows whale_alert.v1, whale_alert.v2
dbt run --select whale_alert.v2
```

---

## 8. Hooks & the audit table

### Every command fails at the end with `on-run-end`

**Cause:** `log_dbt_run()` could not insert into `BTC.AUDIT.DBT_AUDIT`
(missing table, missing schema, or no `INSERT` grant). Because the hook fails,
dbt marks the whole run as errored even if all models succeeded.

**Fix**

```sql
CREATE SCHEMA IF NOT EXISTS BTC.AUDIT;
CREATE TABLE IF NOT EXISTS BTC.AUDIT.DBT_AUDIT (
  INVOCATION_ID  VARCHAR,
  RUN_STARTED_AT TIMESTAMP_TZ,
  DBT_COMMAND    VARCHAR,
  TARGET_PROFILE VARCHAR,
  TARGET_NAME    VARCHAR,
  TARGET_USER    VARCHAR,
  DBT_VERSION    VARCHAR
);
GRANT INSERT, SELECT ON BTC.AUDIT.DBT_AUDIT TO ROLE DBT_ROLE;
```

Test the macro directly:

```powershell
dbt run-operation log_dbt_run
```

### `dbt_command` contains a broken quote

**Cause:** a command with an apostrophe. The macro already doubles single
quotes (`| replace("'", "''")`), so this should not happen — if it does, check
that the macro was not edited.

---

## 9. Python model

### `ModuleNotFoundError: No module named 'pyarrow'`

**Cause:** the package list in `dbt.config(packages=[...])` is missing a
dependency, or the Python environment was not provisioned.

**Fix:** add it to the list and rebuild:

```python
dbt.config(materialized="table", packages=["pandas", "pyarrow", "simplejson"])
```

### Python model runs out of memory

**Cause:** `dbt.ref('stg_btc').to_pandas()` materializes the entire table in
the Python runtime.

**Fix:** filter/aggregate in Snowpark before `to_pandas()`, or keep the SQL
model as the production path (it is here). The Python model exists for parity
testing, not scale.

### `stg_btc_outputs_py` row count differs from the SQL model

**Cause:** different filters or explode semantics.

**Fix:** check `df_final[df_final['address'].notnull()]` matches
`where f.value:address is not null`, and that column casing is uppercased.

---

## 10. Docs

### `dbt docs serve` — port already in use

```powershell
dbt docs serve --port 8081
```

### Docs site shows no column types

**Cause:** `catalog.json` missing — `dbt docs generate` needs a successful
build/connection.

**Fix**

```powershell
dbt build
dbt docs generate
```

### Docs site shows no lineage for the dashboard

**Cause:** the exposure is malformed or `depends_on` uses a bad ref.

**Fix:** `dbt parse` will fail on an invalid `ref()`. Confirm with
`dbt ls --select +exposure:btc_whale_alerts_dashboard`.

---

## 11. Windows / PowerShell

| Symptom | Fix |
| :--- | :--- |
| `Activate.ps1 cannot be loaded because running scripts is disabled` | `Set-ExecutionPolicy -Scope CurrentUser RemoteSigned` |
| `dbt : The term 'dbt' is not recognized` | Activate `.venv`, or call `.\.venv\Scripts\dbt.exe`. |
| `--vars '{...}'` is mangled | Wrap in single quotes; PowerShell treats `{` specially. |
| Selector with `+` does nothing | Quote it: `--select "+whale_alert_top_10"`. |
| Path too long / deep `target` | Enable long paths, or keep the project near the drive root. |
| Colours/ANSI garbage in logs | Use `--no-use-colors`, or read `logs/dbt.log`. |

---

## 12. "USD column is NULL"

**Cause:** `convert_to_usd()` looks up the seed row for `current_date()` in the
**Snowflake session timezone**. If the session timezone is not UTC, the date
can differ from the `... UTC` seed date around midnight; or today's row is
simply missing.

**Diagnose**

```sql
SELECT CURRENT_DATE(), CURRENT_TIMESTAMP(), CURRENT_TIMEZONE();

SELECT COUNT(*) FROM BTC.BTC_SURANI.BTC_USD_MAX
WHERE TO_DATE(REPLACE(event_date, ' UTC', '')) = CURRENT_DATE();
```

**Fix:** add today's row to the seed, or set the session timezone:

```sql
ALTER SESSION SET TIMEZONE = 'UTC';
```

(Long-term: make the macro fall back to the latest available price — see the
hero challenges in 05.)

---

## 13. "Top 10 is not sorted"

**Cause:** a Snowflake **table** has no guaranteed row order; `ORDER BY` in a
model's final `SELECT` is cosmetic once materialized.

**Fix:** order at query time (`SELECT ... ORDER BY total_sent DESC`), or rely
on the `QUALIFY` ranking for membership and sort in the BI layer. `ORDER BY`
inside the model is kept for readability of the compiled SQL, not as a
guarantee.

---

## 14. Error index

| Error fragment | Section |
| :--- | :--- |
| `Could not find profile` | §1 |
| `JWT token is invalid` | §1 |
| `Insufficient privileges` | §1 |
| `Object does not exist` | §1, §3 |
| `No active warehouse` | §1 |
| `found 2 packages` | §2 |
| `depends on a node named` | §2 |
| `unexpected '}'` | §4 |
| `invalid identifier` | §4 |
| `Delete+insert requires a unique_key` | §5 |
| `enforced contract that failed` | §7 |
| `unpinned reference to versioned model` | §7 |
| `slated for deprecation` | §7 |
| `on-run-end` failure | §8 |
| `No module named 'pyarrow'` | §9 |
| `port already in use` | §10 |

---

## 15. When you are truly stuck

1. Re-run with `--debug` and read the **first** error, not the last.
2. Reproduce in isolation: `dbt build --select <one model>`.
3. Read `target/compiled/...` and paste the SQL into Snowflake — if it fails
   there too, it is SQL, not dbt.
4. Compare `target/run/...` to see the DDL wrapper (merge/delete+insert).
5. Check `QUERY_HISTORY` for the actual statement and error code.
6. `dbt clean && dbt deps && dbt parse` to rule out stale state.
7. If it only fails in CI, diff the profile/target and the manifest
   (`--state`) — environment, not code.

Next: [08-cheatsheet.md](08-cheatsheet.md).
