{#
  ============================================================================
  GENERIC TEST : assert_valid_btc_address(model, column_name)
  USED IN      : models/schema.yml  ->  data_tests: assert_valid_btc_address
  ----------------------------------------------------------------------------
  HOW GENERIC TESTS WORK
    A generic test is just a SELECT that returns the BAD rows. dbt fails the
    test when the query returns at least one row, and passes when it returns
    zero rows. That is why the WHERE clause below is inverted ("NOT valid").

  WHAT COUNTS AS VALID
    Mainnet address prefixes:
      1...   legacy P2PKH addresses
      3...   P2SH (script hash) addresses
      bc1... native SegWit (bech32 / bech32m) addresses
    Testnet prefixes (m, n, 2, tb1) are intentionally rejected - this project
    only models mainnet data.
  ============================================================================
#}
{% test assert_valid_btc_address(model, column_name) %}

select
    *
from {{ model }}

-- The model/column are injected by dbt at compile time, so the test can be
-- attached to any column of any model from schema.yml without new SQL.
-- NULL addresses pass the test (NOT (NULL) is NULL, which is not TRUE);
-- use a not_null test alongside this one if NULLs must be rejected.
where NOT (
    {{ column_name }} like '1%' or
    {{ column_name }} like '3%' or
    {{ column_name }} like 'bc1%'
)

{% endtest %}
