"""
============================================================================
MODEL        : stg_btc_outputs_py
LAYER        : Staging (Python alternative to stg_btc_outputs.sql)
GRAIN        : One row per transaction output
UPSTREAM     : ref('stg_btc')
MATERIALIZED : table
----------------------------------------------------------------------------
PURPOSE
    Python-model equivalent of stg_btc_outputs.sql. It exists so the
    dbt_utils.equal_rowcount test in schema.yml can prove that the SQL
    (LATERAL FLATTEN) and Python (pandas explode) implementations of the
    same flattening logic produce the same number of rows.

WHY PYTHON HERE
    The SQL version is the production path - it flattens inside Snowflake.
    This model pulls the data into the Python runtime instead, which is
    useful when the transformation is easier to express in pandas, but it
    is much more expensive for large tables. Keep it as a parity check.
============================================================================
"""

# pandas is used for explode/json_normalize, pyarrow is required by Snowpark
# for DataFrame.to_pandas() (the Arrow bridge), and simplejson parses the
# VARIANT/JSON strings that Snowflake returns for the OUTPUTS column.
import pandas
import pyarrow
import simplejson


def model(dbt, session):
    # `materialized="table"` matches the SQL staging model so the row counts
    # are directly comparable. `packages` declares the Python dependencies;
    # dbt installs/pins them in the model's isolated environment.
    dbt.config(materialized="table", packages=["pandas", "pyarrow", "simplejson"])

    # to_pandas() pulls the whole upstream relation into memory. Fine for a
    # training/parity check, but it is the main reason this is not the
    # production path for a full Bitcoin history.
    df = dbt.ref("stg_btc").to_pandas()

    # Snowflake hands VARIANT back as a JSON string in pandas; decode it into
    # real Python lists/dicts so pandas can explode the array.
    df["OUTPUTS"] = df["OUTPUTS"].apply(simplejson.loads)

    # explode() turns one row with an N-element list into N rows (the pandas
    # equivalent of LATERAL FLATTEN). reset_index(drop=True) gives a clean
    # 0..n-1 index, which matters because concat() below aligns on the index.
    df_exploded = df.explode("OUTPUTS").reset_index(drop=True)

    # json_normalize() expands each {"address": ..., "value": ...} dict into
    # columns. Only the two keys we need are kept, mirroring the SQL model.
    df_outputs = pandas.json_normalize(df_exploded["OUTPUTS"])[["address", "value"]]

    # axis=1 concatenates column-wise: the original transaction columns plus
    # the flattened address/value pair for each output.
    df_final = pandas.concat(
        [df_exploded.drop(columns=["OUTPUTS"]), df_outputs], axis=1
    )

    # Drop outputs without an address (script/OP_RETURN outputs) to match the
    # `where f.value:address is not null` filter in the SQL model.
    df_final = df_final[df_final["address"].notnull()]

    # Snowflake folds unquoted identifiers to upper case. Uppercasing here
    # keeps the Python model's schema aligned with stg_btc_outputs.sql so the
    # row-count comparison and any downstream ref() behave identically.
    df_final.columns = [col.upper() for col in df_final.columns]

    return df_final
