{#
  ============================================================================
  MACRO        : convert_to_usd(column_name)
  USED BY      : models/marts/whale_alert_v1.sql
  ----------------------------------------------------------------------------
  PURPOSE
    Converts a BTC-denominated column expression into USD using the closing
    price stored in the `btc_usd_max` seed for the current date.

  ARGUMENT
    column_name : a STRING containing a SQL expression, e.g. 'w.total_sent'.
                  It is a string (not a number) so the macro can be reused on
                  any column/expression, but it also means the caller is
                  responsible for passing a safe, known identifier - never
                  interpolate user input here.

  RETURNS
    A parenthesised scalar expression that can be aliased in a SELECT list.
    The parentheses are required: without them the surrounding expression
    (e.g. a division or a concatenation) could bind to only part of the
    subquery and change operator precedence.
  ============================================================================
#}
{% macro convert_to_usd(column_name) %}
  ({{ column_name }} * (
      -- Correlated scalar subquery: returns exactly one price row. If the
      -- seed has no row for today the subquery yields NULL, so the converted
      -- amount becomes NULL rather than raising an error - the dashboard
      -- shows a blank instead of a wrong number.
      select close_price_usd
      from {{ ref('btc_usd_max') }}
      -- The seed stores event_date as text like '2026-01-01 00:00:00 UTC'.
      -- Snowflake's TO_DATE cannot parse the trailing ' UTC', so it is
      -- stripped before casting. This keeps the CSV human-readable instead
      -- of forcing a TIMESTAMP column into the seed.
      where to_date(replace(event_date, ' UTC', '')) = current_date()
  ))
{% endmacro %}
