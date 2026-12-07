{{
    config(
        materialized='incremental' if is_incremental_compatible() else 'table',
        unique_key='unique_key',
        partition_by={"field": "event_day", "data_type": "date"} if target.type not in ('spark', 'databricks', 'duckdb') else ['event_day'],
        cluster_by='event_day',
        incremental_strategy = 'insert_overwrite' if target.type in ('bigquery', 'databricks', 'spark', 'lakecompute') else 'delete+insert',
        file_format = 'delta' 
    )
}}

with event_data_raw as (

    select events.*
    from {{ ref('stg_amplitude__event') }} as events

    {% if is_incremental() %}
    where event_day >= {{ amplitude.amplitude_lookback(from_date='max(event_day)', datepart = 'day', interval=var('lookback_window', 7)) }}
    {% endif %}
),

-- deduplicate
event_data as (

    select *
    from (
        select
            *,
            case when _insert_id is not null
                then row_number() over (partition by _insert_id {{ fivetran_utils.partition_by_source_relation(package_name='amplitude') }} order by client_upload_time desc)
                else row_number() over (partition by event_id, device_id, client_event_time, amplitude_user_id {{ fivetran_utils.partition_by_source_relation(package_name='amplitude') }} order by client_upload_time desc)
            end as nth_event_record

        from event_data_raw
        ) as duplicates
    where nth_event_record = 1
),

event_type as (

    select * 
    from {{ ref('stg_amplitude__event_type') }}
),

session_data as (

    select *
    from {{ ref('amplitude__sessions') }}
),

event_enhanced as (

    select
        event_data.source_relation
        , event_data.unique_event_id
        , event_data.unique_session_id
        , cast(event_data.amplitude_user_id as {{ dbt.type_string() }}) as amplitude_user_id
        , event_data.event_id
        , event_data.event_type
        , event_data.event_time
        , event_data.event_day
        , event_type.unique_event_type_id

        {% if var('event_properties_to_pivot') %},
        {{ fivetran_utils.pivot_json_extract(string = 'event_properties', list_of_properties = var('event_properties_to_pivot')) }}
        {% endif %}

        , event_type.event_type_id
        , event_type.event_type_name
        , event_data.session_id
        , row_number() over (partition by session_id {{ fivetran_utils.partition_by_source_relation(package_name='amplitude', alias='event_data') }} order by event_time asc) as session_event_number
        , row_number() over (partition by amplitude_user_id {{ fivetran_utils.partition_by_source_relation(package_name='amplitude', alias='event_data') }} order by event_time asc) as user_event_number
        , event_data.group_types

        {% if var('group_properties_to_pivot') %},
        {{ fivetran_utils.pivot_json_extract(string = 'group_properties', list_of_properties = var('group_properties_to_pivot')) }}
        {% endif %}

        , cast(event_data.user_id as {{ dbt.type_string() }}) as user_id
        , event_data.user_creation_time

        {% if var('user_properties_to_pivot') %},
        {{ fivetran_utils.pivot_json_extract(string = 'user_properties', list_of_properties = var('user_properties_to_pivot')) }}
        {% endif %}

        , event_data.amplitude_id
        , event_data.app
        , event_data.project_name
        , event_data.version_name
        , event_data.client_event_time
        , event_data.client_upload_time
        , event_data.server_received_time
        , event_data.server_upload_time
        , event_data.city
        , event_data.country
        , event_data.region
        , event_data.data
        , event_data.location_lat
        , event_data.location_lng
        , event_data.device_brand
        , event_data.device_carrier
        , event_data.device_family
        , event_data.device_id
        , event_data.device_manufacturer
        , event_data.device_model
        , event_data.device_type
        , event_data.ip_address
        , event_data.os_name
        , event_data.os_version
        , event_data.platform
        , event_data.language
        , event_data.dma
        , event_data.schema
        , event_data.start_version
        , event_type.totals
        , event_type.value
        , session_data.events_per_session
        , session_data.session_started_at
        , session_data.session_ended_at
        , session_data.user_session_number
        , session_data.session_started_at_day
        , session_data.session_ended_at_day
        , session_data.session_length_in_minutes
        , session_data.is_first_user_session
        , session_data.minutes_in_between_sessions

    from event_data
    left join event_type
        on event_data.source_relation = event_type.source_relation
        and event_data.event_type_id = event_type.event_type_id
    left join session_data
        on event_data.source_relation = session_data.source_relation
        and event_data.unique_session_id = session_data.unique_session_id
),

final as (

    select
        *,
        {{ dbt_utils.generate_surrogate_key(['source_relation','unique_event_id','unique_event_type_id']) }} as unique_key
    from event_enhanced
)

select *
from final