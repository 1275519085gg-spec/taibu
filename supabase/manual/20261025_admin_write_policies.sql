-- ============================================================================
-- 补齐管理后台的写权限策略（RLS）
--
-- 现象：管理后台修改 AI 模型 / 网关 / 绑定 / 公告时，接口返回 404「模型不存在」。
-- 根因：这些表的 SELECT 策略允许管理员读取，但缺少 UPDATE/DELETE/INSERT 策略。
--       UPDATE 被 RLS 过滤掉 0 行 → .maybeSingle() 得到 null → 接口误判为「不存在」→ 404。
-- 验证：用管理员会话 token 直连 REST 执行 PATCH 返回 0 行，
--       换成 service_role 则返回 1 行（证明不是数据问题，是策略缺失）。
--
-- 修法：给 4 张管理表补 authenticated 角色的写策略，
--       判定条件与读取一致，统一用 public.is_admin_user()（本次已随 RPC 一起补上）。
--
-- 执行：Supabase Dashboard → SQL Editor → 粘贴 → Run
-- 说明：策略是「宽松策略取并集」，新增策略不会削弱已有策略；
--       若已有等价策略，重复执行也只是替换成同名策略。
-- ============================================================================

DO $$
DECLARE
  v_table text;
  v_op text;
  v_policy text;
  v_tables text[] := ARRAY['ai_models', 'ai_gateways', 'ai_model_gateway_bindings', 'announcements'];
BEGIN
  FOREACH v_table IN ARRAY v_tables LOOP
    FOREACH v_op IN ARRAY ARRAY['SELECT', 'INSERT', 'UPDATE', 'DELETE'] LOOP
      v_policy := 'admin_' || lower(v_op) || '_' || v_table;

      EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I', v_policy, v_table);

      IF v_op = 'SELECT' THEN
        EXECUTE format(
          'CREATE POLICY %I ON public.%I FOR SELECT TO authenticated USING (public.is_admin_user())',
          v_policy, v_table);
      ELSIF v_op = 'INSERT' THEN
        EXECUTE format(
          'CREATE POLICY %I ON public.%I FOR INSERT TO authenticated WITH CHECK (public.is_admin_user())',
          v_policy, v_table);
      ELSE
        EXECUTE format(
          'CREATE POLICY %I ON public.%I FOR %s TO authenticated USING (public.is_admin_user()) WITH CHECK (public.is_admin_user())',
          v_policy, v_table, v_op);
      END IF;
    END LOOP;
  END LOOP;
END
$$;

-- 自检：列出这 4 张表上与管理员相关的策略
SELECT tablename, policyname, cmd, roles::text, qual, with_check
FROM pg_policies
WHERE schemaname = 'public'
  AND tablename IN ('ai_models', 'ai_gateways', 'ai_model_gateway_bindings', 'announcements')
  AND policyname LIKE 'admin_%'
ORDER BY tablename, cmd;
