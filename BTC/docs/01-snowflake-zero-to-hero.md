# 01 — Snowflake from zero to hero

Everything you need to go from "no Snowflake account" to "I can create the
objects this dbt project needs, connect with key-pair auth, and inspect what
dbt built".

---

## 1. The 5-minute mental model

| Layer | Object | Question it answers |
| :--- | :--- | :--- |
| Identity | **User** | Who is connecting? |
| Authorization | **Role** | What am I allowed to touch? |
| Compute | **Warehouse** | Which machines run my query (and bill credits)? |
| Storage | **Database → Schema → Table/View** | Where does the data live? |
| Governance | **Grants, tags, policies, resource monitors** | Who can see/spend what? |

You always operate **through a role**, **on a warehouse**, **inside a
database.schema**. Those five session settings are what `CURRENT_*()`
functions report.

---

## 2. Get an account

1. Sign up for a Snowflake trial (30 days, free credits) or use your
   organisation's account.
2. Note your **account identifier** — it looks like `ORGNAME-ACCOUNTNAME`
   (e.g. `MKNOBGE-MW11651`). This is what goes in `account:` in the dbt
   profile.
3. Open **Snowsight** (the web UI). For this playbook you can do everything in
   a worksheet; SnowSQL / the `snow` CLI are optional.

Recommended client options:

| Client | When to use |
| :--- | :--- |
| **Snowsight worksheet** | Zero install; great for the SQL in this file. |
| **SnowSQL** | Scripted/repeatable CLI runs, CI checks. |
| **Snowflake CLI (`snow`)** | Modern CLI with `snow sql`, dbt integration. |
| **VS Code + Snowflake extension** | Editing SQL with autocomplete. |

---

## 3. Create the objects this project expects

Paste into a Snowsight worksheet as `ACCOUNTADMIN` (bootstrap only — see §4 for
the least-privilege role dbt should actually use).

```sql
-- ---------------------------------------------------------------------------
-- Compute: a small warehouse is plenty for this project. It suspends itself
-- after 60 idle seconds so it stops burning credits.
-- ---------------------------------------------------------------------------
CREATE WAREHOUSE IF NOT EXISTS COMPUTE_WH
  WAREHOUSE_SIZE      = 'X-SMALL'
  AUTO_SUSPEND        = 60
  AUTO_RESUME         = TRUE
  INITIALLY_SUSPENDED = TRUE
  COMMENT             = 'dbt training warehouse';

-- ---------------------------------------------------------------------------
-- Storage: one database, four schemas with distinct jobs.
-- ---------------------------------------------------------------------------
CREATE DATABASE IF NOT EXISTS BTC;

CREATE SCHEMA IF NOT EXISTS BTC.BTC_SCHEMA
  COMMENT = 'Raw Bitcoin feed loaded outside dbt (read-only for dbt)';

CREATE SCHEMA IF NOT EXISTS BTC.BTC_SURANI
  COMMENT = 'dbt dev output (profile target dev2)';

CREATE SCHEMA IF NOT EXISTS BTC.PROD
  COMMENT = 'dbt production output (profile target prod)';

CREATE SCHEMA IF NOT EXISTS BTC.AUDIT
  COMMENT = 'dbt run audit log written by the on-run-end hook';
```

Verify:

```sql
SHOW DATABASES LIKE 'BTC';
SHOW SCHEMAS IN DATABASE BTC;
SHOW WAREHOUSES LIKE 'COMPUTE_WH';
```

### 3.1 The audit table

`macros/log_dbt_run.sql` inserts into `btc.audit.dbt_audit` at the end of
**every** dbt command. If the table does not exist, the hook fails the run.
Create it once:

```sql
CREATE TABLE IF NOT EXISTS BTC.AUDIT.DBT_AUDIT (
  INVOCATION_ID    VARCHAR,
  RUN_STARTED_AT   TIMESTAMP_TZ,
  DBT_COMMAND      VARCHAR,
  TARGET_PROFILE   VARCHAR,
  TARGET_NAME      VARCHAR,
  TARGET_USER      VARCHAR,
  DBT_VERSION      VARCHAR
);

-- Handy for "what ran recently?" queries.
CREATE OR REPLACE VIEW BTC.AUDIT.DBT_AUDIT_RECENT AS
SELECT *
FROM BTC.AUDIT.DBT_AUDIT
ORDER BY RUN_STARTED_AT DESC
LIMIT 100;
```

### 3.2 The raw source table

The project reads `BTC.BTC_SCHEMA.BTC` (declared in `models/source.yml`) with
at least these columns:

| Column | Type | Used for |
| :--- | :--- | :--- |
| `HASH_KEY` | VARCHAR | transaction key (`unique_key`) |
| `BLOCK_TIMESTAMP` | TIMESTAMP_NTZ | incremental watermark + freshness |
| `BLOCK_NUMBER` | NUMBER | carried through staging |
| `IS_COINBASE` | BOOLEAN | coinbase filter |
| `OUTPUTS` | VARIANT (array of `{address, value}`) | flattened by `stg_btc_outputs` |

If you are recreating the feed locally, a minimal shape is:

```sql
CREATE TABLE IF NOT EXISTS BTC.BTC_SCHEMA.BTC (
  HASH_KEY        VARCHAR,
  BLOCK_NUMBER    NUMBER,
  BLOCK_TIMESTAMP TIMESTAMP_NTZ,
  IS_COINBASE     BOOLEAN,
  OUTPUTS         VARIANT
);
```

> The real training data is loaded by the course ingestion job. dbt only reads
> it — never point dbt at a table it is supposed to write.

---

## 4. Roles and grants (do this instead of ACCOUNTADMIN)

The checked-in profile uses `ACCOUNTADMIN`, which is fine for a personal
training account and wrong for anything shared. A scoped role needs:

- `USAGE` on the warehouse (run queries),
- `USAGE` on the database and output schema,
- `CREATE TABLE` / `CREATE VIEW` in the output schema (dbt materializes),
- `SELECT` on the raw source schema (read only),
- `INSERT` on the audit table.

```sql
USE ROLE ACCOUNTADMIN;

CREATE ROLE IF NOT EXISTS DBT_ROLE;

-- Compute
GRANT USAGE ON WAREHOUSE COMPUTE_WH TO ROLE DBT_ROLE;

-- Output schemas: dbt must be able to create/replace objects
GRANT USAGE ON DATABASE BTC TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA BTC.BTC_SURANI TO ROLE DBT_ROLE;
GRANT USAGE, CREATE TABLE, CREATE VIEW ON SCHEMA BTC.PROD       TO ROLE DBT_ROLE;

-- Raw source: read only, including tables created later by ingestion
GRANT USAGE ON SCHEMA BTC.BTC_SCHEMA TO ROLE DBT_ROLE;
GRANT SELECT ON ALL TABLES    IN SCHEMA BTC.BTC_SCHEMA TO ROLE DBT_ROLE;
GRANT SELECT ON FUTURE TABLES IN SCHEMA BTC.BTC_SCHEMA TO ROLE DBT_ROLE;
GRANT SELECT ON ALL VIEWS     IN SCHEMA BTC.BTC_SCHEMA TO ROLE DBT_ROLE;
GRANT SELECT ON FUTURE VIEWS  IN SCHEMA BTC.BTC_SCHEMA TO ROLE DBT_ROLE;

-- Audit hook
GRANT USAGE ON SCHEMA BTC.AUDIT TO ROLE DBT_ROLE;
GRANT INSERT, SELECT ON BTC.AUDIT.DBT_AUDIT TO ROLE DBT_ROLE;

-- Let the human use the role
GRANT ROLE DBT_ROLE TO USER <YOUR_USER>;
```

Verify what the role can do:

```sql
SHOW GRANTS TO ROLE DBT_ROLE;
SHOW GRANTS OF ROLE DBT_ROLE;
```

Then set `role: DBT_ROLE` in the dbt profile. If something fails with
"Insufficient privileges", the grant above is the first place to look (see
07-troubleshooting).

> `FUTURE TABLES`/`FUTURE VIEWS` grants only apply to objects created **after**
> the grant. Existing objects need `ON ALL ...`.

---

## 5. Connect dbt with key-pair authentication

This repo's profile uses **key-pair auth** (no password), with the private key
path read from `DBT_PRIVATE_KEY_PATH`. Passwords in profiles are the most
common credential leak; keys are easier to rotate and can be scoped per user.

### 5.1 Generate the key pair

Use OpenSSL (Git Bash on Windows, or any Unix shell):

```bash
mkdir -p ~/.dbt
cd ~/.dbt

# Private key, unencrypted PKCS#8 (required by the Snowflake connector)
openssl genrsa 2048 | openssl pkcs8 -topk8 -inform PEM -out rsa_key.p8 -nocrypt

# Public key
openssl rsa -in rsa_key.p8 -pubout -out rsa_key.pub
```

If your security policy requires a passphrase, drop `-nocrypt` and set
`private_key_passphrase` in the profile via `env_var()`.

### 5.2 Register the public key on the user

Snowflake wants the **body only** — no `-----BEGIN/END PUBLIC KEY-----` lines
and no line breaks.

```powershell
# PowerShell helper
$pub = Get-Content "$HOME\.dbt\rsa_key.pub" -Raw
$pub = $pub -replace '-----BEGIN PUBLIC KEY-----','' `
            -replace '-----END PUBLIC KEY-----','' `
            -replace '\s',''
$pub
```

```sql
ALTER USER <YOUR_USER> SET RSA_PUBLIC_KEY = '<paste the single-line key>';
```

Verify the fingerprint matches what dbt will send:

```sql
DESCRIBE USER <YOUR_USER>;
-- RSA_PUBLIC_KEY_FP should be present
```

### 5.3 Point dbt at the key

```powershell
# Current session only
$env:DBT_PRIVATE_KEY_PATH = "$HOME\.dbt\rsa_key.p8"

# Persist for your user
[Environment]::SetEnvironmentVariable('DBT_PRIVATE_KEY_PATH', "$HOME\.dbt\rsa_key.p8", 'User')
```

The profile (`profiles.yml`, not committed) looks like this — note the target
this repo actually uses:

```yaml
BTC:
  target: dev2
  outputs:
    dev2:
      type: snowflake
      account: <ORG>-<ACCOUNT>          # e.g. MKNOBGE-MW11651
      user: <YOUR_USER>
      private_key_path: "{{ env_var('DBT_PRIVATE_KEY_PATH') }}"
      role: DBT_ROLE                    # or ACCOUNTADMIN in a personal account
      database: BTC
      schema: BTC_SURANI                # dev output schema
      warehouse: COMPUTE_WH
      threads: 3

    prod:
      type: snowflake
      account: <ORG>-<ACCOUNT>
      user: <YOUR_USER>
      private_key_path: "{{ env_var('DBT_PRIVATE_KEY_PATH') }}"
      role: DBT_ROLE
      database: BTC
      schema: PROD
      warehouse: COMPUTE_WH
      threads: 3
```

Where dbt looks for it, in order:

1. `--profiles-dir <path>`
2. `$DBT_PROFILES_DIR`
3. current directory
4. `~/.dbt/`

### 5.4 Prove the connection

```powershell
cd D:\DBT\dbt-training\BTC
dbt debug
```

Expected: `All checks passed!` If not, see 07-troubleshooting §"JWT / key pair".

---

## 6. SnowSQL (optional but useful)

Config file: `%USERPROFILE%\.snowsql\config` on Windows,
`~/.snowsql/config` on Unix.

```ini
[connections.btc_dev]
accountname     = <ORG>-<ACCOUNT>
username        = <YOUR_USER>
private_key_path = C:\Users\<you>\.dbt\rsa_key.p8
authenticator   = SNOWFLAKE_JWT
dbname          = BTC
schemaname      = BTC_SURANI
warehousename   = COMPUTE_WH
rolename        = DBT_ROLE
```

```bash
snowsql -c btc_dev -q "select current_user(), current_role(), current_database(), current_schema(), current_warehouse();"
```

Non-interactive script run (useful in CI):

```bash
snowsql -c btc_dev -f docs/verify.sql -o output_format=csv -o header=true
```

---

## 7. Day-to-day SQL every dbt developer needs

### 7.1 Session context

```sql
SELECT CURRENT_USER(), CURRENT_ROLE(), CURRENT_DATABASE(),
       CURRENT_SCHEMA(), CURRENT_WAREHOUSE(), CURRENT_ACCOUNT();
```

### 7.2 Browse what dbt built

```sql
SHOW TABLES  IN SCHEMA BTC.BTC_SURANI;
SHOW VIEWS   IN SCHEMA BTC.BTC_SURANI;
SHOW COLUMNS IN TABLE BTC.BTC_SURANI.WHALE_ALERT_V1;

SELECT TABLE_NAME, TABLE_TYPE, ROW_COUNT, BYTES, CREATED, LAST_ALTERED
FROM BTC.INFORMATION_SCHEMA.TABLES
WHERE TABLE_SCHEMA = 'BTC_SURANI'
ORDER BY TABLE_NAME;
```

### 7.3 Inspect a table

```sql
DESCRIBE TABLE BTC.BTC_SURANI.WHALE_ALERT_V1;

-- The DDL Snowflake would use to recreate it (great for spotting drift)
SELECT GET_DDL('TABLE', 'BTC.BTC_SURANI.WHALE_ALERT_V1');

-- Row count and freshness at a glance
SELECT COUNT(*) AS rows,
       MIN(BLOCK_TIMESTAMP) AS oldest_block,
       MAX(BLOCK_TIMESTAMP) AS newest_block
FROM BTC.BTC_SURANI.STG_BTC;
```

### 7.4 Find the SQL dbt actually ran

Every dbt statement carries the comment configured in `dbt_project.yml`
(`query-comment: "This was run by DBT"`), so query history is searchable:

```sql
SELECT START_TIME, USER_NAME, ROLE_NAME, WAREHOUSE_NAME,
       EXECUTION_STATUS, TOTAL_ELAPSED_TIME, QUERY_TEXT
FROM TABLE(BTC.INFORMATION_SCHEMA.QUERY_HISTORY(RESULT_LIMIT => 200))
WHERE QUERY_TEXT ILIKE '%This was run by DBT%'
ORDER BY START_TIME DESC;
```

Longer retention (365 days, ~45 min latency):

```sql
SELECT *
FROM SNOWFLAKE.ACCOUNT_USAGE.QUERY_HISTORY
WHERE QUERY_TEXT ILIKE '%whale_alert%'
ORDER BY START_TIME DESC
LIMIT 50;
```

### 7.5 Cost and warehouse control

```sql
ALTER WAREHOUSE COMPUTE_WH SUSPEND;   -- stop billing now
ALTER WAREHOUSE COMPUTE_WH RESUME;

-- Auto-suspend guardrail
ALTER WAREHOUSE COMPUTE_WH SET AUTO_SUSPEND = 60;

-- Credit-spend guardrail
CREATE RESOURCE MONITOR IF NOT EXISTS BTC_MONITOR
  WITH CREDIT_QUOTA = 100
  TRIGGERS
    ON 90 PERCENT DO NOTIFY
    ON 100 PERCENT DO SUSPEND;
ALTER WAREHOUSE COMPUTE_WH SET RESOURCE_MONITOR = BTC_MONITOR;
```

Warehouse sizes (credits/hour while running):

| Size | Credits/hr | Use for |
| :--- | ---: | :--- |
| X-Small | 1 | this project |
| Small | 2 | heavier transforms |
| Medium | 4 | large joins / backfills |
| Large+ | 8+ | rare, deliberate |

### 7.6 Time travel, clone, undrop — your safety net

```sql
-- What did the table look like an hour ago?
SELECT * FROM BTC.BTC_SURANI.WHALE_ALERT_V1 AT (OFFSET => -3600);

-- Snapshot a schema before a risky full refresh
CREATE SCHEMA BTC.BTC_SURANI_BACKUP CLONE BTC.BTC_SURANI;

-- Restore an accidentally dropped table (within the retention window)
UNDROP TABLE BTC.BTC_SURANI.WHALE_ALERT_V1;
```

Time-travel retention is 1 day on Standard, up to 90 days on Enterprise.

### 7.7 Load a file (how the raw source usually arrives)

```sql
CREATE STAGE IF NOT EXISTS BTC.BTC_SCHEMA.BTC_STAGE
  FILE_FORMAT = (TYPE = CSV FIELD_OPTIONALLY_ENCLOSED_BY = '"' SKIP_HEADER = 1);

PUT file://C:\data\btc.csv @BTC.BTC_SCHEMA.BTC_STAGE AUTO_COMPRESS = TRUE;
LIST @BTC.BTC_SCHEMA.BTC_STAGE;

COPY INTO BTC.BTC_SCHEMA.BTC
FROM @BTC.BTC_SCHEMA.BTC_STAGE
FILE_FORMAT = (TYPE = CSV FIELD_OPTIONALLY_ENCLOSED_BY = '"' SKIP_HEADER = 1)
ON_ERROR = 'CONTINUE';
```

`PUT` only works from SnowSQL / the CLI, not from a Snowsight worksheet.

---

## 8. Zero-to-hero checklist

- [ ] I know my account identifier (`ORG-ACCOUNT`).
- [ ] `COMPUTE_WH` exists and auto-suspends.
- [ ] `BTC` database has `BTC_SCHEMA`, `BTC_SURANI`, `PROD`, `AUDIT`.
- [ ] `BTC.AUDIT.DBT_AUDIT` exists.
- [ ] `BTC.BTC_SCHEMA.BTC` exists and has rows.
- [ ] A scoped `DBT_ROLE` exists (or I accept `ACCOUNTADMIN` on a personal account).
- [ ] Key pair generated, public key registered on my user.
- [ ] `DBT_PRIVATE_KEY_PATH` points at the private key.
- [ ] `dbt debug` passes.
- [ ] I can find dbt's queries in `QUERY_HISTORY` by comment.
- [ ] I know how to `SUSPEND` the warehouse and how to time-travel a table.

Next: [02-dbt-zero-to-hero.md](02-dbt-zero-to-hero.md).
