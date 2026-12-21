-- ============================================================
-- 会话链路：AI 分析结果落库 + 会话增删改
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0100_restore_session_rpcs.sql
-- ============================================================

-- 来源：20260211_remove_service_role_key_phase2.sql
CREATE OR REPLACE FUNCTION public.is_admin_user()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.users u
    WHERE u.id = auth.uid() AND u.is_admin = true
  );
$$;
REVOKE ALL ON FUNCTION public.is_admin_user() FROM public, anon;
GRANT EXECUTE ON FUNCTION public.is_admin_user() TO authenticated, service_role;

-- 来源：20260409_021500_admin_session_rpc_alignment.sql
CREATE OR REPLACE FUNCTION public.replace_conversation_messages(
  p_conversation_id uuid,
  p_messages jsonb
) RETURNS void
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_owner uuid;
BEGIN
  IF auth.uid() IS NULL AND auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF COALESCE(jsonb_typeof(p_messages), 'null') <> 'array' THEN
    RAISE EXCEPTION 'messages must be an array' USING ERRCODE = '22023';
  END IF;

  SELECT user_id
  INTO v_owner
  FROM public.conversations
  WHERE id = p_conversation_id;

  IF v_owner IS NULL THEN
    RAISE EXCEPTION 'conversation not found';
  END IF;

  IF auth.uid() IS NOT NULL
    AND auth.uid() <> v_owner
    AND NOT public.is_admin_user()
  THEN
    RAISE EXCEPTION 'permission denied' USING ERRCODE = '42501';
  END IF;

  UPDATE public.conversations
  SET messages = COALESCE(p_messages, '[]'::jsonb),
      updated_at = now()
  WHERE id = p_conversation_id;

  DELETE FROM public.conversation_messages
  WHERE conversation_id = p_conversation_id;

  INSERT INTO public.conversation_messages (
    conversation_id,
    sequence,
    message_id,
    role,
    content,
    metadata,
    created_at
  )
  SELECT
    p_conversation_id,
    elements.ordinality::integer - 1,
    COALESCE(elements.value->>'id', gen_random_uuid()::text),
    COALESCE(elements.value->>'role', 'assistant'),
    COALESCE(elements.value->>'content', ''),
    (elements.value - 'id' - 'role' - 'content' - 'createdAt'),
    COALESCE(NULLIF(elements.value->>'createdAt', '')::timestamptz, now())
  FROM jsonb_array_elements(COALESCE(p_messages, '[]'::jsonb)) WITH ORDINALITY AS elements(value, ordinality);
END;
$$;
REVOKE ALL ON FUNCTION public.replace_conversation_messages(uuid, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.replace_conversation_messages(uuid, jsonb) TO authenticated, service_role;

-- 来源：20260409_021500_admin_session_rpc_alignment.sql
CREATE OR REPLACE FUNCTION public.create_conversation_with_messages(
  p_user_id uuid,
  p_title text,
  p_personality text DEFAULT NULL,
  p_source_type text DEFAULT NULL,
  p_source_data jsonb DEFAULT NULL,
  p_messages jsonb DEFAULT '[]'::jsonb
) RETURNS text
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_conversation_id uuid;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF NOT public.is_admin_user() AND v_actor_id <> p_user_id THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF COALESCE(jsonb_typeof(p_messages), 'null') <> 'array' THEN
    RAISE EXCEPTION 'messages must be an array' USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.conversations (
    user_id,
    title,
    personality,
    source_type,
    source_data,
    messages
  )
  VALUES (
    p_user_id,
    COALESCE(NULLIF(p_title, ''), '新对话'),
    COALESCE(NULLIF(p_personality, ''), 'general'),
    p_source_type,
    p_source_data,
    '[]'::jsonb
  )
  RETURNING id
  INTO v_conversation_id;

  PERFORM public.replace_conversation_messages(v_conversation_id, COALESCE(p_messages, '[]'::jsonb));

  RETURN v_conversation_id::text;
END;
$$;
REVOKE ALL ON FUNCTION public.create_conversation_with_messages(uuid, text, text, text, jsonb, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.create_conversation_with_messages(uuid, text, text, text, jsonb, jsonb) TO authenticated, service_role;

-- 来源：20260409_021500_admin_session_rpc_alignment.sql
CREATE OR REPLACE FUNCTION public.update_conversation_with_messages(
  p_conversation_id uuid,
  p_title text DEFAULT NULL,
  p_title_present boolean DEFAULT false,
  p_personality text DEFAULT NULL,
  p_personality_present boolean DEFAULT false,
  p_messages jsonb DEFAULT NULL,
  p_messages_present boolean DEFAULT false
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor_id uuid := auth.uid();
  v_owner uuid;
BEGIN
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT user_id
  INTO v_owner
  FROM public.conversations
  WHERE id = p_conversation_id
  FOR UPDATE;

  IF v_owner IS NULL THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;

  IF NOT public.is_admin_user() AND v_actor_id <> v_owner THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF p_messages_present AND COALESCE(jsonb_typeof(p_messages), 'null') <> 'array' THEN
    RAISE EXCEPTION 'messages must be an array' USING ERRCODE = '22023';
  END IF;

  UPDATE public.conversations
  SET
    title = CASE WHEN p_title_present THEN p_title ELSE title END,
    personality = CASE WHEN p_personality_present THEN p_personality ELSE personality END,
    updated_at = now()
  WHERE id = p_conversation_id;

  IF p_messages_present THEN
    PERFORM public.replace_conversation_messages(p_conversation_id, COALESCE(p_messages, '[]'::jsonb));
  END IF;

  RETURN jsonb_build_object('status', 'ok');
END;
$$;
REVOKE ALL ON FUNCTION public.update_conversation_with_messages(uuid, text, boolean, text, boolean, jsonb, boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.update_conversation_with_messages(uuid, text, boolean, text, boolean, jsonb, boolean) TO authenticated, service_role;
