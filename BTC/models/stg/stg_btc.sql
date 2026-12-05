{#
  ============================================================================
  MODEL        : stg_btc
  LAYER        : Staging (1:1 with the raw source)
  GRAIN        : One row per Bitcoin transaction (HASH_KEY is unique)
  SOURCE       : BTC.BTC_SCHEMA.BTC  ->  declared in models/source.yml
  MATERIALIZED : incremental, merge on HASH_KEY
  ----------------------------------------------------------------------------
  PURPOSE
    Thin, typed pass-through of the raw BTC transaction feed. No business
    logic lives here. The only things this model adds are:
      1. run-level bookkeeping (invocation_id), and
      2. the incremental watermark that every downstream model depends on.
    Keeping staging "dumb" means every business rule is visible in the marts
    and can be changed without touching ingestion.
  ============================================================================
#}

{{ config(
    materialized='incremental',
    incremental_strategy='merge',
    unique_key='HASH_KEY'
) }}

{#
  WHY THESE ARGUMENTS
    materialized='incremental'
        The source feed is append-only and grows every ~10 minutes (one block).
        A full rebuild would re-scan the whole chain on every run, so we only
        process new blocks after the first build.
    incremental_strategy='merge'
        A block can be re-emitted (re-org / late-arriving transactions), so the
        same HASH_KEY may show up in more than one batch. MERGE upserts on the
        key instead of appending, which keeps the model idempotent - running
        dbt twice does not duplicate rows.
    unique_key='HASH_KEY'
        The transaction hash is the natural primary key of the source. The
        column name must match the source casing exactly (Snowflake folds
        unquoted identifiers to upper case).
#}

select
    -- Run metadata: lets us trace any row back to the dbt invocation that
    -- wrote it. `invocation_id` is a dbt built-in evaluated at compile time,
    -- so it is a constant for every row produced by a single run.
    -- Assumption: the raw source has no column called INVOCATION_ID.
    '{{ invocation_id }}' as invocation_id,
    *
from {{ source('BTC', 'BTC') }}

{% if is_incremental() %}
    -- Only applied when the target table already exists AND this is not a
    -- --full-refresh. The boundary uses >= (not >) on purpose: the newest
    -- block may still be receiving transactions between two runs, so we
    -- re-read that block and let the MERGE upsert the updated rows.
    where BLOCK_TIMESTAMP >= (select max(BLOCK_TIMESTAMP) from {{ this }})
{% endif %}
