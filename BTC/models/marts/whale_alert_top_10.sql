{#
  ============================================================================
  MODEL        : whale_alert_top_10
  LAYER        : Marts (presentation slice)
  GRAIN        : One row per address, maximum 10 rows
  UPSTREAM     : ref('whale_alert')  -> resolves to latest_version (currently v1)
  MATERIALIZED : table (set in dbt_project.yml for the whole marts folder)
  ----------------------------------------------------------------------------
  PURPOSE
    Thin "top N" wrapper used by the dashboard/exec summary. Kept as its own
    model (instead of a LIMIT inside whale_alert) so the full aggregate is
    still available for ad-hoc analysis.
  ============================================================================
#}

-- ref() without a version picks `latest_version` from schema.yml, which is
-- currently 1 (the version that includes total_sent_usd). If the team promotes
-- v2 to latest, this model automatically follows and its compiled column list
-- changes - review the contract before promoting.
select
    *
from {{ ref('whale_alert') }}

-- QUALIFY filters on a window function in the same query, so we do not need
-- a subquery/CTE just to rank rows. Ties are broken non-deterministically by
-- Snowflake; add a tiebreaker (e.g. output_address) if a stable top-10 list
-- is required.
qualify row_number() over (order by total_sent desc) <= 10

-- Keep the output ordered for readability in the warehouse UI. Note that SQL
-- result order is not guaranteed unless ORDER BY is present.
order by total_sent desc
