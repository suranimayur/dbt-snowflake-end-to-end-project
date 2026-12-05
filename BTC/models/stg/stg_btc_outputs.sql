{#
  ============================================================================
  MODEL        : stg_btc_outputs
  LAYER        : Staging (flattened / normalised source)
  GRAIN        : One row per transaction OUTPUT (one tx -> many outputs)
  UPSTREAM     : ref('stg_btc')
  MATERIALIZED : incremental, delete+insert on HASH_KEY
  ----------------------------------------------------------------------------
  PURPOSE
    The raw feed stores each transaction's outputs as a single VARIANT array
    (OUTPUTS). This model explodes that array so every recipient address and
    its value becomes its own row - the shape needed to answer "who received
    how much BTC?".
  ============================================================================
#}

{{ config(
    materialized='incremental',
    incremental_strategy='delete+insert',
    unique_key='hash_key'
) }}

{#
  WHY THESE ARGUMENTS
    materialized='incremental'
        Same reasoning as stg_btc: only flatten the blocks we have not seen.
    incremental_strategy='delete+insert'
        A transaction has MANY outputs, so HASH_KEY is NOT unique in this
        model - it repeats once per output. MERGE would therefore be unsafe
        (it could only keep one row per key). DELETE+INSERT deletes every
        target row whose hash_key appears in the incoming batch, then inserts
        the whole batch, which makes re-processing a block idempotent.
    unique_key='hash_key'
        The delete key. Snowflake identifiers are case-insensitive here, so
        'hash_key' matches the HASH_KEY column produced by ref('stg_btc').
#}

with flattened_outputs as (

    select
        -- Descriptive columns carried through from the parent transaction.
        tx.hash_key,
        tx.block_number,
        tx.block_timestamp,
        tx.is_coinbase,

        -- Semi-structured access: f.value is one element of the OUTPUTS array.
        -- `:address` / `:value` read the JSON keys, the :: casts pin the type
        -- so downstream models get a real STRING / FLOAT instead of VARIANT.
        f.value:address::string as output_address,
        f.value:value::FLOAT    as output_value

    from {{ ref('stg_btc') }} tx,
        -- LATERAL FLATTEN turns one transaction row into N rows, one per array
        -- element. `input => outputs` is the VARIANT column being exploded;
        -- the alias `f` exposes f.value (element) and f.index (position).
        lateral flatten(input => outputs) f

    -- Outputs with no address are script/OP_RETURN outputs (e.g. data
    -- inscriptions). They cannot hold a spendable balance, so they are not
    -- useful for address-level analysis.
    where f.value:address is not null

    {% if is_incremental() %}
        -- Same watermark trick as stg_btc: only flatten blocks newer than
        -- (or equal to) the newest block already loaded. `tx.` is required
        -- because the flattened alias `f` also has columns in scope.
        and tx.BLOCK_TIMESTAMP >= (select max(BLOCK_TIMESTAMP) from {{ this }})
    {% endif %}
)

select
    -- Provenance column added at the very end of the pipeline stage so the
    -- lineage of every output row is auditable.
    '{{ invocation_id }}' as invocation_id,
    hash_key,
    block_number,
    block_timestamp,
    is_coinbase,
    output_address,
    output_value
from flattened_outputs
