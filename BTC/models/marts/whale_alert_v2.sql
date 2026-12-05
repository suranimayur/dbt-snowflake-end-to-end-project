{#
  ============================================================================
  MODEL        : whale_alert  (version 2 -> file whale_alert_v2.sql)
  LAYER        : Marts (business-facing aggregate)
  GRAIN        : One row per Bitcoin output address
  UPSTREAM     : ref('stg_btc_transactions')  (ephemeral, non-coinbase only)
  MATERIALIZED : table (set in dbt_project.yml for the whole marts folder)
  ----------------------------------------------------------------------------
  PURPOSE
    Same whale aggregation as v1, but WITHOUT the USD conversion. v2 is the
    schema-evolution example: it proves a versioned model can change its
    column set while v1 keeps serving the existing dashboard unchanged.
  ============================================================================
#}

{#
  WHY A v2 EXISTS
    schema.yml defines `whale_alert` with latest_version: 1 and a v2 entry
    that includes all columns except total_sent_usd. Consumers that use
    ref('whale_alert') resolve to the latest version (v1 today); the
    dashboard is pinned to ref('whale_alert', v=1). When v2 is promoted to
    latest, the USD column can be dropped without breaking pinned consumers.
    The conversion logic itself lives in macros/btc_utils.sql.
#}

with whales as (
    select
        -- Reporting grain: one row per recipient address.
        output_address,

        -- Total BTC received across all qualifying transfers.
        sum(output_value) as total_sent,

        -- Number of individual transfers above the whale threshold.
        count(*) as txn_count

    from {{ ref('stg_btc_transactions') }}

    -- Whale threshold: only transfers strictly larger than 10 BTC count.
    -- Applied pre-aggregation so small transfers never contribute to the sum.
    where output_value > 10

    group by output_address
)

select
    -- Lineage / audit column, constant for the whole dbt invocation.
    '{{ invocation_id }}' as invocation_id,
    w.output_address,
    w.total_sent,
    w.txn_count

from whales w

-- Deterministic ordering: biggest holder first, which is also what the
-- top-10 downstream model slices from.
order by total_sent desc
