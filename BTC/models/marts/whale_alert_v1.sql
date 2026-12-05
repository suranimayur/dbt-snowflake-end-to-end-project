{#
  ============================================================================
  MODEL        : whale_alert  (version 1 -> file whale_alert_v1.sql)
  LAYER        : Marts (business-facing aggregate)
  GRAIN        : One row per Bitcoin output address
  UPSTREAM     : ref('stg_btc_transactions')  (ephemeral, non-coinbase only)
  MATERIALIZED : table (set in dbt_project.yml for the whole marts folder)
  ----------------------------------------------------------------------------
  PURPOSE
    "Whale alert": aggregate every transfer above 10 BTC per address and
    convert the BTC total to USD at today's close price.
  ============================================================================
#}

{#
  WHY THIS FILE IS CALLED whale_alert_v1.sql
    schema.yml declares a versioned model called `whale_alert` with
    latest_version: 1. dbt maps each `v:` entry to the matching file suffix
    (whale_alert_v1.sql, whale_alert_v2.sql). Downstream models that use
    ref('whale_alert') get the latest version; dashboards can pin
    ref('whale_alert', v=1) so a schema change never breaks them silently.
#}

with whales as (
    select
        -- One row per recipient address: this is the reporting grain.
        output_address,

        -- Total BTC received by the address. FLOAT is kept (rather than
        -- NUMBER) to match the column contract declared in schema.yml.
        sum(output_value) as total_sent,

        -- Number of qualifying outputs, i.e. how many "whale" transfers the
        -- address received. count(*) is safe here because output_value is
        -- already filtered to be non-null by the > 10 predicate.
        count(*) as txn_count

    from {{ ref('stg_btc_transactions') }}

    -- The 10 BTC threshold is the definition of a "whale" transfer. It is
    -- applied BEFORE the aggregation so that only large individual transfers
    -- are counted, not the sum of many small ones.
    where output_value > 10

    group by output_address
)

select
    -- Row-level lineage: which dbt run produced this aggregate.
    '{{ invocation_id }}' as invocation_id,
    w.output_address,
    w.total_sent,
    w.txn_count,

    -- USD conversion is delegated to a macro so the price-join logic lives in
    -- exactly one place. The macro expects a column *name* as a string.
    {{ convert_to_usd('w.total_sent') }} as total_sent_usd
from whales w

-- Largest whales first: the dashboard shows this table top-down.
order by total_sent desc
