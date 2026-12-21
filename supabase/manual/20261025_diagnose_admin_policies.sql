-- ============================================================================
-- 诊断：为什么管理后台 PATCH 报「模型不存在」（404）
--
-- 现象：用管理员会话（authenticated 角色）执行 UPDATE 被 RLS 过滤成 0 行，
--       .maybeSingle() 得到 null → 接口误判为「模型不存在」→ 404。
--       换成 service_role 同一语句返回 1 行，证明不是数据问题。
--
-- 本脚本只读，不修改任何数据。请把结果贴回给我。
-- ============================================================================

-- 1) 这 4 张表的 RLS 开关 + 现有全部策略
SELECT
    c.relname                                        AS 表名,
    c.relrowsecurity                                 AS RLS已启用,
    c.relforcerowsecurity                            AS RLS强制,
    COALESCE(p.polname, '(无策略)')                  AS 策略名,
    COALESCE(p.polcmd::text, '-')                    AS 命令,
    COALESCE(p.polroles::text, '-')                  AS 适用角色,
    pg_get_expr(p.polqual, p.polrelid)              AS USING条件,
    pg_get_expr(p.polwithcheck, p.polrelid)         AS WITH_CHECK条件
FROM pg_class c
LEFT JOIN pg_policy p ON p.polrelid = c.oid
WHERE c.relnamespace = 'public'::regnamespace
  AND c.relname IN ('ai_models', 'ai_gateways', 'ai_model_gateway_bindings', 'announcements')
ORDER BY c.relname, p.polcmd, p.polname;

-- 2) 上次补的函数是否都在（is_admin_user 是新策略的判定依据）
SELECT p.proname AS 函数名,
       pg_get_function_identity_arguments(p.oid) AS 参数签名
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('is_admin_user', 'create_conversation_with_messages', 'admin_list_mcp_keys')
ORDER BY p.proname;

-- 3) 管理员账号在 users 表里的 is_admin（应为 true）
SELECT id, nickname, is_admin, membership
FROM public.users
ORDER BY created_at
LIMIT 10;
