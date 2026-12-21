-- ============================================================
-- 命盘档案 / 历史删除 / 记录导入
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0700_restore_profile_and_history_rpcs.sql
-- ============================================================

-- 来源：20260408_z_remaining_transactional_multi_write_rpcs.sql
CREATE OR REPLACE FUNCTION public.save_bazi_case_profile_as_service(
  p_user_id uuid,
  p_chart_id uuid,
  p_master_review jsonb,
  p_owner_feedback jsonb,
  p_events jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_profile_id uuid;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF COALESCE(jsonb_typeof(p_events), 'null') <> 'array' THEN
    RAISE EXCEPTION 'events must be an array' USING ERRCODE = '22023';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.bazi_charts
    WHERE id = p_chart_id
      AND user_id = p_user_id
  ) THEN
    RETURN jsonb_build_object('status', 'chart_not_found');
  END IF;

  PERFORM pg_advisory_xact_lock(hashtext('bazi_case_profile'), hashtext(p_chart_id::text));

  INSERT INTO public.bazi_case_profiles (
    user_id,
    bazi_chart_id,
    master_review,
    owner_feedback,
    updated_at
  )
  VALUES (
    p_user_id,
    p_chart_id,
    p_master_review,
    p_owner_feedback,
    now()
  )
  ON CONFLICT (bazi_chart_id) DO UPDATE
  SET
    user_id = EXCLUDED.user_id,
    master_review = EXCLUDED.master_review,
    owner_feedback = EXCLUDED.owner_feedback,
    updated_at = now()
  RETURNING id
  INTO v_profile_id;

  DELETE FROM public.bazi_case_events
  WHERE profile_id = v_profile_id
    AND user_id = p_user_id;

  INSERT INTO public.bazi_case_events (
    profile_id,
    user_id,
    bazi_chart_id,
    event_date,
    category,
    title,
    detail
  )
  SELECT
    v_profile_id,
    p_user_id,
    p_chart_id,
    event_date,
    category,
    title,
    NULLIF(detail, '')
  FROM jsonb_to_recordset(p_events) AS event_row(
    event_date date,
    category text,
    title text,
    detail text
  );

  RETURN jsonb_build_object(
    'status', 'ok',
    'profile_id', v_profile_id
  );
END;
$$;
REVOKE ALL ON FUNCTION public.save_bazi_case_profile_as_service(uuid, uuid, jsonb, jsonb, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.save_bazi_case_profile_as_service(uuid, uuid, jsonb, jsonb, jsonb) TO authenticated, service_role;

-- 来源：20260723_100000_create_meihua_xiaoliuren_web.sql
CREATE OR REPLACE FUNCTION public.delete_history_item_and_conversation(
  p_history_type text,
  p_history_id text
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public
AS $$
DECLARE
  v_user_id uuid;
  v_table_name text;
  v_conversation_id uuid;
BEGIN
  v_user_id := auth.uid();
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  CASE p_history_type
    WHEN 'tarot' THEN v_table_name := 'tarot_readings';
    WHEN 'liuyao' THEN v_table_name := 'liuyao_divinations';
    WHEN 'mbti' THEN v_table_name := 'mbti_readings';
    WHEN 'hepan' THEN v_table_name := 'hepan_charts';
    WHEN 'palm' THEN v_table_name := 'palm_readings';
    WHEN 'face' THEN v_table_name := 'face_readings';
    WHEN 'qimen' THEN v_table_name := 'qimen_charts';
    WHEN 'daliuren' THEN v_table_name := 'daliuren_divinations';
    WHEN 'meihua' THEN v_table_name := 'meihua_divinations';
    WHEN 'xiaoliuren' THEN v_table_name := 'xiaoliuren_divinations';
    ELSE RAISE EXCEPTION 'invalid history type' USING ERRCODE = '22023';
  END CASE;

  EXECUTE format(
    'SELECT conversation_id FROM public.%I WHERE id::text = $1 AND user_id = $2 FOR UPDATE',
    v_table_name
  ) INTO v_conversation_id USING p_history_id, v_user_id;

  IF NOT FOUND THEN RETURN false; END IF;

  EXECUTE format(
    'DELETE FROM public.%I WHERE id::text = $1 AND user_id = $2',
    v_table_name
  ) USING p_history_id, v_user_id;

  IF v_conversation_id IS NOT NULL THEN
    PERFORM public.delete_conversation_graph(v_conversation_id::text);
  END IF;
  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_history_item_and_conversation(text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.delete_history_item_and_conversation(text, text) TO authenticated, service_role;
