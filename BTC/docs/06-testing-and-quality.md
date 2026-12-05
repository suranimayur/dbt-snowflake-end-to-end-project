# 06 — Testing & data quality

A test in dbt is a **query that returns the rows that are wrong**. Zero rows =
pass. One row = fail. Everything else follows from that.

---

## 1. Why this project tests what it tests

| Risk | Test | Where |
| :--- | :--- | :--- |
| Duplicate transactions break the merge key | `unique` + `not_null` on `stg_btc.HASH_KEY` | `models/schema.yml` |
| Bad/garbage addresses reach the dashboard | `assert_valid_btc_address` | `models/schema.yml` + `tests/generic/crypto_utils.sql` |
| SQL and Python flattening disagree | `dbt_utils.equal_rowcount` | `models/schema.yml` |
| Schema drift breaks a BI tool | enforced contract on `whale_alert` | `models/schema.yml` |
| Ingestion stalls silently | source freshness | `models/source.yml` |
| Nobody knows who ran what | audit hook | `macros/log_dbt_run.sql` |

Note what is **not** tested: formatting, row order, exact row counts of marts
(they change with the chain). Tests should assert invariants, not snapshots.

---

## 2. The five tests in this project

### 2.1 `not_null` + `unique` on `HASH_KEY`

```yaml
- name: HASH_KEY
  data_tests:
    - not_null
    - unique
```

- `not_null` → `select * from model where HASH_KEY is null`
- `unique` → `select HASH_KEY, count(*) from model group by 1 having count(*) > 1`

These are the two guarantees `merge` needs: every row has a key, and no key
appears twice. Without them, a bad merge can silently drop rows.

### 2.2 Custom generic test: `assert_valid_btc_address`

`tests/generic/crypto_utils.sql`:

```sql
{% test assert_valid_btc_address(model, column_name) %}
select *
from {{ model }}
where NOT (
    {{ column_name }} like '1%' or
    {{ column_name }} like '3%' or
    {{ column_name }} like 'bc1%'
)
{% endtest %}
```

Anatomy of a generic test:

| Piece | Meaning |
| :--- | :--- |
| `{% test <name>(model, column_name) %}` | Declares a reusable test. |
| `model` | The relation being tested (injected by dbt). |
| `column_name` | The column from YAML (injected by dbt). |
| `select ... where <bad rows>` | The assertion. |
| `{% endtest %}` | Ends the definition. |

Used in YAML:

```yaml
- name: output_address
  data_tests:
    - assert_valid_btc_address
```

Because the test is declared on `whale_alert` (the versioned model), dbt
applies it to **every enabled version** — that is why the compiled output has
both `assert_valid_btc_address_whale_alert_v1_output_address.sql` and
`..._v2_...`.

**NULL behaviour:** `NOT (NULL like '1%')` evaluates to `NULL`, which is not
`TRUE`, so NULL addresses are **not** returned and therefore **pass** this
test. If NULLs must be rejected, add a separate `not_null` test. This is a
deliberate, documented choice — not an accident.

### 2.3 `dbt_utils.equal_rowcount` — the parity test

```yaml
- name: stg_btc_outputs
  data_tests:
    - dbt_utils.equal_rowcount:
        arguments:
          compare_model: ref('stg_btc_outputs_py')
```

This compiles to a comparison of two counts and fails if they differ. It is
the referee between:

- `stg_btc_outputs.sql` → Snowflake `LATERAL FLATTEN`
- `stg_btc_outputs_py.py` → pandas `explode`

Two implementations of the same transformation are only useful if they are
provably equivalent. If someone changes the SQL filter (e.g. drops the
`address is not null` clause), this test fails immediately.

> `arguments:` is required because `dbt_project.yml` sets
> `flags.require_generic_test_arguments_property: true`. Old-style top-level
> keys are rejected on purpose — the explicit block is unambiguous and
> forward-compatible.

---

## 3. Test configuration you should know

```yaml
- name: output_address
  data_tests:
    - assert_valid_btc_address:
        config:
          severity: error        # warn | error (default: error)
          where: "block_timestamp >= dateadd('day', -7, current_date())"
        arguments: {}            # parameters for the generic test
```

| Option | Effect |
| :--- | :--- |
| `severity: warn` | Failure shows `WARN`, does not fail the build. |
| `severity: error` | Failure fails the build (default). |
| `where:` | Test only a slice (essential on big tables). |
| `limit:` | Cap rows returned by the failure query. |
| `store_failures: true` | Write failing rows to a table for inspection. |
| `store_failures_as: table\|view` | Shape of that table. |
| `enabled: false` | Temporarily disable a test. |

Run a subset:

```powershell
dbt test --select stg_btc
dbt test --select whale_alert,test_type:generic
dbt test --select source:BTC
dbt test --select test_name:not_null
```

---

## 4. Generic vs singular tests

| | Generic | Singular |
| :--- | :--- | :--- |
| Defined in | `tests/generic/*.sql` + `schema.yml` | `tests/*.sql` |
| Reusable | Yes (parameterised) | No (one-off) |
| Applied to | A model/column/version | Nothing — it is its own node |
| Use for | Repeated invariants (unique, not null, address format) | A single cross-model rule |

Example singular test for this project — "no address may appear twice in the
top 10":

```sql
-- tests/assert_top10_addresses_unique.sql
select output_address
from {{ ref('whale_alert_top_10') }}
group by output_address
having count(*) > 1
```

Singular tests need no YAML entry; dbt discovers them in `tests/`.

---

## 5. Contracts — schema-level guarantees

```yaml
- name: whale_alert
  config:
    contract:
      enforced: true
  columns:
    - name: total_sent
      data_type: float
```

What an enforced contract does:

- checks the model produces **exactly** the declared columns (no extras, no
  missing);
- checks compatible **data types**;
- fails the build at `dbt run` time if either drifts.

What it does **not** do on Snowflake:

- enforce `primary_key` / `foreign_key` / `unique` physically — Snowflake
  stores those as metadata only;
- validate values. That is still a test's job.

Rule of thumb: contract the **marts** that BI consumes, not every staging
model. Contracts on volatile staging models create churn without protecting a
consumer.

---

## 6. Source freshness — the ingestion SLA

```yaml
freshness:
  warn_after:  {count: 1, period: hour}
  error_after: {count: 3, period: hour}
loaded_at_field: BLOCK_TIMESTAMP
```

```powershell
dbt source freshness
```

```
PASS stg freshness of BTC.BTC ............ [PASS in 0.42s]
```

Interpretation:

| Result | Meaning | Action |
| :--- | :--- | :--- |
| `pass` | Newest block is < 1h old. | None. |
| `warn` | 1–3h stale. | Check the ingestion job. |
| `error` | > 3h stale. | Page whoever owns ingestion. |

Freshness is a property of the **source**, not of dbt. A freshness failure
should never be "fixed" by re-running dbt.

Store freshness results for dashboards:

```sql
-- sources.json is produced by `dbt source freshness`
SELECT * FROM TABLE(BTC.INFORMATION_SCHEMA.QUERY_HISTORY(RESULT_LIMIT => 20))
WHERE QUERY_TEXT ILIKE '%freshness%';
```

---

## 7. The audit hook as an observability layer

`macros/log_dbt_run.sql` runs on `on-run-end` and inserts one row per
invocation into `BTC.AUDIT.DBT_AUDIT`:

| Column | Tells you |
| :--- | :--- |
| `INVOCATION_ID` | Correlates with `invocation_id` inside every model row. |
| `RUN_STARTED_AT` | When the run began. |
| `DBT_COMMAND` | The exact CLI command (`dbt build --select ...`). |
| `TARGET_PROFILE` / `TARGET_NAME` | Which profile/target (dev vs prod). |
| `TARGET_USER` | Which Snowflake user ran it. |
| `DBT_VERSION` | Reproducibility. |

Useful queries:

```sql
-- Runs per day
SELECT DATE_TRUNC('day', run_started_at) AS day, COUNT(*) AS runs
FROM BTC.AUDIT.DBT_AUDIT
GROUP BY 1 ORDER BY 1 DESC;

-- Which models a run touched (join on the lineage column)
SELECT invocation_id, COUNT(*) AS rows_written
FROM BTC.BTC_SURANI.WHALE_ALERT_V1
GROUP BY invocation_id
ORDER BY rows_written DESC
LIMIT 10;
```

The second query works because every model selects `'{{ invocation_id }}' as
invocation_id`. That single column turns row-level lineage into a join key.

---

## 8. Quality gates for CI

Recommended gate order (cheap → expensive):

```powershell
dbt parse                          # syntax / refs
dbt build --select state:modified+ --defer --state .\prod-manifest
dbt test --select state:modified+ --store-failures
dbt source freshness               # scheduled, not per-PR
```

Rules:

1. A failing `unique`/`not_null` blocks merge — those are grain guarantees.
2. A failing address test blocks merge — it means bad data reached a mart.
3. A `warn`-severity test is visible but non-blocking; use it only for
   exploratory checks, never for grain.
4. `--warn-error` if deprecation warnings must be fixed before merge.

---

## 9. What to test when you add a model

Checklist for a new model:

- [ ] Grain is documented in the model header.
- [ ] The key column(s) have `unique` + `not_null` (or
      `dbt_utils.unique_combination_of_columns`).
- [ ] Enumerations have `accepted_values`.
- [ ] Foreign keys have `relationships`.
- [ ] Numeric measures have a sane range (`dbt_utils.accepted_range` or
      `expression_is_true`).
- [ ] If it joins, row count is not inflated (compare to the driving table).
- [ ] If it is consumed by BI, it has an enforced contract.
- [ ] If it is incremental, the key is genuinely unique **in the target**.

---

## 10. Anti-patterns

| Anti-pattern | Why it hurts | Better |
| :--- | :--- | :--- |
| Testing exact row counts of a mart | Changes with every new block; constant false alarms. | Test invariants (uniqueness, ranges, parity). |
| `severity: warn` on grain tests | Failures hide in a sea of warnings. | `error` for grain; `warn` only for exploratory checks. |
| No `where:` on a billion-row table | Test scans the whole table on every build. | Test the recent partition. |
| Tests only on marts | Bad data flows through staging unnoticed; debugging is harder. | Test staging keys first, marts second. |
| Contracting everything | Every harmless column addition becomes a breaking change. | Contract consumer-facing marts. |
| A test that cannot fail | `where 1=0` passes forever and gives false confidence. | Verify a test fails when you inject a bad row. |
| Fixing freshness by rerunning dbt | dbt is not the ingestion job. | Fix the loader / pipeline. |

---

## 11. Advanced: unit tests

dbt also supports **unit tests** — SQL-level tests with fixed input rows and
expected output, defined under `unit_tests:` in a properties file. They are
useful for pure logic (e.g. the `> 10` threshold or the address predicate)
because they do not depend on warehouse data.

This project does not use them yet; the integration tests above are the
priority. If you add one, put it next to the model it tests and keep the input
fixture small (3–5 rows) so failures are readable.

---

## 12. Reference: test → compiled SQL

For any test, the compiled query is in
`target/compiled/BTC/models/schema.yml/`. Reading it is the fastest way to
understand a failure:

```powershell
Get-ChildItem target\compiled\BTC\models\schema.yml
Get-Content   target\compiled\BTC\models\schema.yml\unique_stg_btc_HASH_KEY.sql
```

Next: [07-troubleshooting.md](07-troubleshooting.md).
