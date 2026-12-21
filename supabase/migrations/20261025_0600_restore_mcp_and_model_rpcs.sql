-- ============================================================
-- MCP Key 管理 / AI 模型绑定
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0600_restore_mcp_and_model_rpcs.sql
-- ============================================================

-- 来源：20260212_mcp_guard_internal_updates.sql
CREATE OR REPLACE FUNCTION public.admin_revoke_mcp_key(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    affected integer := 0;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.users u
        WHERE u.id = auth.uid() AND u.is_admin = true
    ) THEN
        RAISE EXCEPTION 'Only admin can revoke mcp key' USING ERRCODE = '42501';
    END IF;

    -- 受控内部更新：仅在当前事务生效
    PERFORM set_config('mingai.mcp_internal_update', '1', true);

    UPDATE public.mcp_api_keys
    SET is_active = false,
        is_banned = true
    WHERE user_id = p_user_id;

    GET DIAGNOSTICS affected = ROW_COUNT;
    RETURN affected > 0;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_revoke_mcp_key(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_revoke_mcp_key(uuid) TO authenticated, service_role;

-- 来源：20260212_mcp_unban_reactivate_keys.sql
CREATE OR REPLACE FUNCTION public.admin_unban_mcp_key(p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    affected integer := 0;
BEGIN
    IF NOT EXISTS (
        SELECT 1
        FROM public.users u
        WHERE u.id = auth.uid() AND u.is_admin = true
    ) THEN
        RAISE EXCEPTION 'Only admin can unban mcp key' USING ERRCODE = '42501';
    END IF;

    -- 受控内部更新：仅在当前事务生效
    PERFORM set_config('mingai.mcp_internal_update', '1', true);

    UPDATE public.mcp_api_keys
    SET is_banned = false,
        is_active = true
    WHERE user_id = p_user_id
      AND is_banned = true;

    GET DIAGNOSTICS affected = ROW_COUNT;
    RETURN affected > 0;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_unban_mcp_key(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_unban_mcp_key(uuid) TO authenticated, service_role;

-- 来源：20260212_mcp_guard_internal_updates.sql
CREATE OR REPLACE FUNCTION public.mcp_reset_key(p_user_id uuid, p_new_key_code text)
RETURNS SETOF public.mcp_api_keys
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
    -- 仅允许用户重置自己的 key
    IF auth.uid() IS NULL OR auth.uid() <> p_user_id THEN
        RAISE EXCEPTION 'Forbidden: can only reset own key' USING ERRCODE = '42501';
    END IF;

    -- 受控内部更新：仅在当前事务生效
    PERFORM set_config('mingai.mcp_internal_update', '1', true);

    RETURN QUERY
    UPDATE public.mcp_api_keys
    SET key_code = p_new_key_code,
        reset_count = reset_count + 1,
        is_active = true,
        last_used_at = NULL
    WHERE user_id = p_user_id
      AND is_banned = false
    RETURNING *;
END;
$$;
REVOKE ALL ON FUNCTION public.mcp_reset_key(uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.mcp_reset_key(uuid, text) TO authenticated, service_role;
