{#
  ============================================================================
  MODEL        : stg_btc_transactions
  LAYER        : Staging (business-filtered view of stg_btc_outputs)
  GRAIN        : One row per non-coinbase transaction output
  UPSTREAM     : ref('stg_btc_outputs')
  MATERIALIZED : ephemeral
  ----------------------------------------------------------------------------
  PURPOSE
    Removes coinbase transactions so that the whale-alert marts only measure
    peer-to-peer value transfers, not mining rewards.
  ============================================================================
#}

{{ config(
    materialized='ephemeral'
) }}

{#
  WHY ephemeral?
    This model is a single WHERE clause on top of another model. Persisting it
    as a table/view would add storage and a build step for zero benefit, so
    dbt compiles it as a CTE that is injected directly into each downstream
    model's SQL. Nothing is created in the warehouse.
    Trade-off: because it is a CTE, it is re-executed once per downstream
    model - cheap here (one filtered scan) but worth knowing for big models.
#}

select
    *
from {{ ref('stg_btc_outputs') }}

-- is_coinbase = true marks the miner reward transaction of a block. Those
-- coins are newly minted (plus fees) and are not a transfer between two
-- wallets, so including them would inflate "whale" volumes with block rewards.
where is_coinbase = false
