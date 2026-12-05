{#
  ============================================================================
  MACRO        : log_dbt_run()
  WIRED UP IN  : dbt_project.yml  ->  on-run-end: "{{ log_dbt_run() }}"
  ----------------------------------------------------------------------------
  PURPOSE
    Writes one audit row per dbt invocation into btc.audit.dbt_audit, so the
    team can answer "who ran what, against which target, and when?" without
    reading CI logs.
  ============================================================================
#}
{% macro log_dbt_run() %}

    {#
      Build the INSERT as a string first ({% set ... %} ... {% endset %}).
      Nothing is executed while the string is assembled; that makes the SQL
      easy to log/debug and keeps the side effect to the single run_query()
      call below.
    #}
    {% set insert_sql %}
        insert into btc.audit.dbt_audit (
            invocation_id,
            run_started_at,
            dbt_command,
            target_profile,
            target_name,
            target_user,
            dbt_version
        )
        values (
            -- dbt built-ins: unique id of this run, its start timestamp and
            -- the dbt version that produced the row.
            '{{ invocation_id }}',
            '{{ run_started_at }}',

            -- invocation_args_dict holds the CLI arguments, e.g.
            -- "dbt run --select whale_alert". Single quotes are doubled so a
            -- command containing an apostrophe cannot break the SQL string.
            '{{ invocation_args_dict["invocation_command"] | replace("'", "''") }}',

            -- Which profile/target (dev, ci, prod) and warehouse user ran it.
            '{{ target.profile_name }}',
            '{{ target.name }}',
            '{{ target.user }}',

            '{{ dbt_version }}'
        )
    {% endset %}

    {# run_query() is the only statement that actually hits the warehouse. #}
    {% do run_query(insert_sql) %}

    {# Surface the write in the dbt console so it is not a silent side effect.
       info=True makes it visible even when dbt is not in debug mode. #}
    {{ log('Logged dbt run ' ~ invocation_id ~ ' to btc.audit.dbt_audit', info=True) }}

{% endmacro %}
