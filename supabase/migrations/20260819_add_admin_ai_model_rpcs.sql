-- ============================================================
-- 20260819_add_admin_ai_model_rpcs.sql
--
-- 背景：代码 src/app/api/admin/ai-models/route.ts 调用了
--       public.admin_create_ai_model_with_binding(jsonb, text)
--       src/app/api/admin/ai-models/[id]/sources/route.ts 调用了
--       public.admin_create_ai_model_binding(...)
--   但仓库内不存在这两个函数的 SQL 定义（grep 不到任何 migration 写过），
--   导致 admin 在前端「创建模型」「添加来源」全部 500。
--   本迁移补齐这两个 SECURITY DEFINER RPC，并以事务方式保证一致性。
-- ============================================================

set search_path = public, pg_temp;

-- ------------------------------------------------------------
-- 1. admin_create_ai_model_with_binding
--    原子事务：插入 ai_models + 插入 ai_model_gateway_bindings（主网关）
--    返回 jsonb 形如 {status, model}
-- ------------------------------------------------------------
create or replace function public.admin_create_ai_model_with_binding(
    p_model jsonb,
    p_primary_gateway_key text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_model_id uuid;
    v_gateway_id uuid;
    v_existing_id uuid;
    v_inserted public.ai_models%rowtype;
    v_model_key text;
    v_error_message text;
begin
    v_model_key := p_model ->> 'model_key';
    if v_model_key is null or v_model_key = '' then
        return jsonb_build_object('status', 'invalid_payload', 'message', 'model_key missing');
    end if;

    -- 已存在则返回 conflict（前端映射为 409）
    select id into v_existing_id
      from public.ai_models
     where model_key = v_model_key
     limit 1;
    if v_existing_id is not null then
        return jsonb_build_object('status', 'conflict', 'model_id', v_existing_id);
    end if;

    -- 校验主网关存在
    select id into v_gateway_id
      from public.ai_gateways
     where gateway_key = p_primary_gateway_key
     limit 1;
    if v_gateway_id is null then
        return jsonb_build_object(
            'status', 'gateway_not_found',
            'gateway_key', p_primary_gateway_key
        );
    end if;

    -- 插入模型（字段命名与前端 POST admin/ai-models 完全一致）
    insert into public.ai_models (
        model_key,
        display_name,
        vendor,
        usage_type,
        routing_mode,
        is_enabled,
        sort_order,
        required_tier,
        supports_reasoning,
        reasoning_required_tier,
        is_reasoning_default,
        supports_vision,
        default_temperature,
        default_top_p,
        default_presence_penalty,
        default_frequency_penalty,
        default_max_tokens,
        default_reasoning_effort,
        reasoning_effort_format,
        custom_parameters,
        description
    ) values (
        p_model ->> 'model_key',
        p_model ->> 'display_name',
        p_model ->> 'vendor',
        coalesce(p_model ->> 'usage_type', 'chat'),
        coalesce(p_model ->> 'routing_mode', 'auto'),
        coalesce((p_model ->> 'is_enabled')::boolean, true),
        coalesce((p_model ->> 'sort_order')::integer, 0),
        coalesce(p_model ->> 'required_tier', 'free'),
        coalesce((p_model ->> 'supports_reasoning')::boolean, false),
        coalesce(p_model ->> 'reasoning_required_tier', 'plus'),
        coalesce((p_model ->> 'is_reasoning_default')::boolean, false),
        coalesce((p_model ->> 'supports_vision')::boolean, false),
        coalesce((p_model ->> 'default_temperature')::numeric, 0.7),
        nullif(p_model ->> 'default_top_p', '')::numeric,
        nullif(p_model ->> 'default_presence_penalty', '')::numeric,
        nullif(p_model ->> 'default_frequency_penalty', '')::numeric,
        nullif(p_model ->> 'default_max_tokens', '')::integer,
        nullif(p_model ->> 'default_reasoning_effort', ''),
        nullif(p_model ->> 'reasoning_effort_format', ''),
        case when p_model ? 'custom_parameters' then (p_model -> 'custom_parameters')::jsonb else null end,
        p_model ->> 'description'
    )
    returning * into v_inserted;

    v_model_id := v_inserted.id;

    -- 插入绑定（priority=0，is_enabled=true）
    insert into public.ai_model_gateway_bindings (
        model_id,
        gateway_id,
        is_enabled,
        priority
    ) values (
        v_model_id,
        v_gateway_id,
        true,
        0
    );

    return jsonb_build_object('status', 'ok', 'model', to_jsonb(v_inserted));
exception
    when others then
        get stacked diagnostics v_error_message = message_text;
        return jsonb_build_object('status', 'error', 'message', v_error_message);
end;
$$;

-- ------------------------------------------------------------
-- 2. admin_create_ai_model_binding
--    给已存在模型追加一个网关绑定
--    返回 jsonb 形如 {status, binding}
--    状态：ok / model_not_found / gateway_not_found / duplicate
-- ------------------------------------------------------------
create or replace function public.admin_create_ai_model_binding(
    p_model_id uuid,
    p_source_key text,
    p_model_id_override text default null,
    p_reasoning_model_id text default null,
    p_is_enabled boolean default true,
    p_priority integer default null,
    p_notes text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
    v_gateway_id uuid;
    v_existing_id uuid;
    v_inserted public.ai_model_gateway_bindings%rowtype;
    v_error_message text;
begin
    -- 校验模型存在
    if not exists (select 1 from public.ai_models where id = p_model_id) then
        return jsonb_build_object('status', 'model_not_found');
    end if;

    -- 校验网关存在
    select id into v_gateway_id
      from public.ai_gateways
     where gateway_key = p_source_key
     limit 1;
    if v_gateway_id is null then
        return jsonb_build_object('status', 'gateway_not_found', 'gateway_key', p_source_key);
    end if;

    -- 判重：同一 model+gateway 不重复绑定
    select id into v_existing_id
      from public.ai_model_gateway_bindings
     where model_id = p_model_id
       and gateway_id = v_gateway_id
     limit 1;
    if v_existing_id is not null then
        return jsonb_build_object('status', 'duplicate', 'binding_id', v_existing_id);
    end if;

    insert into public.ai_model_gateway_bindings (
        model_id,
        gateway_id,
        model_id_override,
        reasoning_model_id,
        is_enabled,
        priority,
        notes
    ) values (
        p_model_id,
        v_gateway_id,
        p_model_id_override,
        p_reasoning_model_id,
        coalesce(p_is_enabled, true),
        coalesce(p_priority, 0),
        p_notes
    )
    returning * into v_inserted;

    return jsonb_build_object('status', 'ok', 'binding', to_jsonb(v_inserted));
exception
    when others then
        get stacked diagnostics v_error_message = message_text;
        return jsonb_build_object('status', 'error', 'message', v_error_message);
end;
$$;

-- ------------------------------------------------------------
-- 权限：service_role 可调用（与 getSystemAdminClient 一致）
-- ------------------------------------------------------------
grant execute on function public.admin_create_ai_model_with_binding(jsonb, text) to service_role;
grant execute on function public.admin_create_ai_model_binding(
    uuid, text, text, text, boolean, integer, text
) to service_role;

-- 匿名/authenticated 不要直连
revoke execute on function public.admin_create_ai_model_with_binding(jsonb, text) from public, anon, authenticated;
revoke execute on function public.admin_create_ai_model_binding(
    uuid, text, text, text, boolean, integer, text
) from public, anon, authenticated;

-- 提示刷新 schema cache（PostgREST/Supabase 自动感知，但有时需要手动 NOTIFY）
notify pgrst, 'reload schema';
