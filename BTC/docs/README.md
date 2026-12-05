# BTC dbt Playbook — from zero to hero

A complete, hands-on guide to the `BTC` dbt project on Snowflake. It starts at
"no account, no tools" and ends at "I can operate, test, document and debug
this project like a production data engineer".

Everything here is written against **this repository** — the commands, model
names, schemas and SQL snippets are the ones the project actually uses.

---

## How to use this playbook

Read in order the first time. Later, jump straight to the file you need.

| # | File | What it answers | Level |
| :- | :--- | :--- | :--- |
| 00 | [00-glossary.md](00-glossary.md) | What is every dbt/Snowflake object called, and where does it live in *this* project? | Concepts |
| 01 | [01-snowflake-zero-to-hero.md](01-snowflake-zero-to-hero.md) | How do I create/connect to Snowflake and run the SQL I need? | 0 → 2 |
| 02 | [02-dbt-zero-to-hero.md](02-dbt-zero-to-hero.md) | How do I install dbt, configure the profile, and run the project? | 0 → 2 |
| 03 | [03-project-anatomy.md](03-project-anatomy.md) | What is the anatomy/ontology of a dbt+Snowflake project, and how is BTC organised? | 2 → 3 |
| 04 | [04-dbt-command-playbook.md](04-dbt-command-playbook.md) | Which dbt command do I run for task X, with which flags? | 2 → 4 |
| 05 | [05-btc-walkthrough-lab.md](05-btc-walkthrough-lab.md) | Step-by-step lab: build, verify and break this project on purpose. | 1 → 4 |
| 06 | [06-testing-and-quality.md](06-testing-and-quality.md) | Tests, contracts, freshness, the audit hook and the Python parity check. | 3 → 4 |
| 07 | [07-troubleshooting.md](07-troubleshooting.md) | Error → cause → fix, for the failures this project actually hits. | 3 → 5 |
| 08 | [08-cheatsheet.md](08-cheatsheet.md) | One-page command reference for Snowflake and dbt. | Reference |

Suggested paths:

- **Analyst / new joiner** → 00 → 03 → 05 (sections 1–3) → 08
- **Data engineer onboarding** → 00 → 01 → 02 → 03 → 04 → 05 → 06 → 07
- **On-call / operator** → 04 → 06 → 07 → 08

---

## The 60-second version

```
Snowflake account
  └── database BTC
        ├── schema BTC_SCHEMA   ← raw source: BTC.BTC_SCHEMA.BTC (read-only)
        ├── schema BTC_SURANI   ← dbt dev target (profile target `dev2`)
        ├── schema PROD         ← dbt prod target
        └── schema AUDIT        ← BTC.AUDIT.DBT_AUDIT (one row per dbt run)

dbt project BTC
  source BTC.BTC_SCHEMA.BTC
    → stg_btc                     incremental / merge on HASH_KEY
    → stg_btc_outputs             incremental / delete+insert, LATERAL FLATTEN
    → stg_btc_transactions        ephemeral, drops coinbase rewards
    → whale_alert v1 / v2         one row per address, transfers > 10 BTC
    → whale_alert_top_10          top 10 by BTC received
  + btc_usd_max seed, customer_snapshot, 5 data tests, 1 exposure,
    convert_to_usd() macro, log_dbt_run() audit hook
```

The fastest possible happy path (details in 01 and 02):

```powershell
cd D:\DBT\dbt-training\BTC
. ..\.venv\Scripts\Activate.ps1     # if dbt is not already on PATH
dbt debug                            # 1. can I reach Snowflake?
dbt deps                             # 2. install dbt_utils
dbt seed                             # 3. load btc_usd_max
dbt build                            # 4. models + tests in DAG order
dbt docs generate                    # 5. build the docs site
dbt docs serve                       # 6. browse it
```

---

## What "good" looks like when you finish

- You can explain the difference between a **source**, a **model**, a **seed**,
  a **snapshot** and an **exposure**, and point to one of each in this repo.
- You can choose a **materialization** (view / table / incremental /
  ephemeral) and justify it.
- You can explain why `stg_btc` uses `merge` while `stg_btc_outputs` uses
  `delete+insert`.
- You can read `dbt build` output and know which node failed and why.
- You can verify any step directly in Snowflake with `SELECT`/`SHOW` commands.
- You can add a new model, a test, a column doc and a version without breaking
  the dashboard.

---

## Conventions used in this playbook

| Convention | Meaning |
| :--- | :--- |
| `PS>` | PowerShell prompt (Windows, this repo's default). |
| `$` | Bash/zsh prompt (macOS/Linux/CI). |
| `<angle brackets>` | Replace with your value. Never commit real values. |
| `BTC.BTC_SURANI` | Fully qualified `DATABASE.SCHEMA` for the `dev2` target. |
| SQL in fenced `sql` blocks | Safe to paste into a Snowflake worksheet or SnowSQL. |
| "Verify" blocks | Queries that prove the preceding command worked. |

> **Never commit credentials.** The profile in this repo uses key-pair auth and
> reads the key path from `DBT_PRIVATE_KEY_PATH`; passwords, private keys and
> `.env` files are git-ignored.
