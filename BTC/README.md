# BTC — dbt project

A small dbt project that turns the raw Bitcoin transaction feed into
**whale-alert** analytics: which addresses are receiving large transfers, and
what those transfers are worth in USD.

## What it does

```
source BTC.BTC_SCHEMA.BTC
        │
        ▼
stg_btc                    incremental, merge on HASH_KEY
        │
        ▼
stg_btc_outputs            incremental, delete+insert on HASH_KEY
  (LATERAL FLATTEN)        one row per transaction output
        │                  ├── stg_btc_outputs_py  (Python parity check)
        ▼
stg_btc_transactions       ephemeral, excludes coinbase rewards
        │
        ▼
whale_alert (v1 / v2)      one row per address, transfers > 10 BTC
        │                  v1 adds total_sent_usd, v2 does not
        ▼
whale_alert_top_10         top 10 addresses by BTC received
        │
        ▼
exposure: btc_whale_alerts_dashboard
```

## Documentation

A full **zero-to-hero playbook** lives in [`docs/`](docs/README.md):

| File | Covers |
| :--- | :--- |
| [docs/00-glossary.md](docs/00-glossary.md) | Ontology/glossary of every dbt + Snowflake concept used here. |
| [docs/01-snowflake-zero-to-hero.md](docs/01-snowflake-zero-to-hero.md) | Snowflake objects, grants, key-pair auth, SQL you need. |
| [docs/02-dbt-zero-to-hero.md](docs/02-dbt-zero-to-hero.md) | Install, profile, first build, incremental behaviour. |
| [docs/03-project-anatomy.md](docs/03-project-anatomy.md) | Anatomy of the project: config hierarchy, models, Jinja, hooks, artifacts. |
| [docs/04-dbt-command-playbook.md](docs/04-dbt-command-playbook.md) | Command/selector/flag reference with recipes. |
| [docs/05-btc-walkthrough-lab.md](docs/05-btc-walkthrough-lab.md) | Hands-on lab, level 0 → hero, with SQL verification. |
| [docs/06-testing-and-quality.md](docs/06-testing-and-quality.md) | Tests, contracts, freshness, audit hook, parity check. |
| [docs/07-troubleshooting.md](docs/07-troubleshooting.md) | Error → cause → fix. |
| [docs/08-cheatsheet.md](docs/08-cheatsheet.md) | One-page reference. |

Start at [`docs/README.md`](docs/README.md).

## Layout

| Path | Purpose |
| --- | --- |
| `models/source.yml` | Declares the raw `BTC` and `CUSTOMERS` sources plus freshness SLAs. |
| `models/schema.yml` | Model descriptions, enforced contract, versioned `whale_alert`, data tests, seed docs, exposures. |
| `models/stg/` | Staging: rename/cast/flatten only, no business rules. |
| `models/marts/` | Business aggregates and presentation slices. |
| `macros/btc_utils.sql` | `convert_to_usd()` — single source of truth for the price join. |
| `macros/log_dbt_run.sql` | `log_dbt_run()` — audit hook wired to `on-run-end`. |
| `tests/generic/crypto_utils.sql` | `assert_valid_btc_address` generic test. |
| `snapshots/snaps.yml` | Type-2 history for `CUSTOMERS.CUSTOMER_STATUS`. |
| `seeds/btc_usd_max.csv` | Daily BTC/USD close prices used by `convert_to_usd()`. |

Every model, macro, test, snapshot and YAML file carries a header block
explaining its grain, upstreams, materialization choice and the reasoning
behind each argument, so the project can be read top-down without outside
context.

## Commands

```bash
dbt deps                 # install dbt_utils (pinned in packages.yml)
dbt seed                 # load btc_usd_max.csv
dbt run                  # build models
dbt test                 # run schema + custom tests
dbt snapshot             # capture customer history
dbt docs generate && dbt docs serve
```

Useful selections:

```bash
dbt run --select stg_btc+            # staging model and everything downstream
dbt run --select +whale_alert_top_10 # just the ancestry of the top-10 mart
dbt build --select +exposure:btc_whale_alerts_dashboard
dbt run --full-refresh --select stg_btc stg_btc_outputs
```

## Conventions

- **Staging is dumb.** Casting, flattening and filtering only; every business
  rule lives in `marts/`.
- **Incremental keys are explicit.** `merge` where the key is unique
  (`stg_btc`), `delete+insert` where a parent row has children
  (`stg_btc_outputs`).
- **`invocation_id` on every model.** Any row can be traced back to the dbt
  run that produced it.
- **Contracts on marts.** `whale_alert` has `contract.enforced: true`, so
  column drift fails the build instead of breaking a dashboard.
- **Versioned models for breaking changes.** Add `whale_alert_v3.sql` and a
  `v: 3` entry rather than editing a version consumers still pin.
