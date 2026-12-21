-- ============================================================================
-- 补齐线上 Supabase 缺失的 30 个事务化 RPC（一次性执行版）
--
-- 用法：Supabase Dashboard → SQL Editor → 新建查询 → 粘贴本文件 → Run
-- 本文件是下面 8 个 migration 的顺序合并，内容与仓库中的分阶段文件完全一致：
--   supabase/migrations/20261025_0100_restore_session_rpcs.sql
--   supabase/migrations/20261025_0200_restore_community_rpcs.sql
--   supabase/migrations/20261025_0300_restore_knowledge_rpcs.sql
--   supabase/migrations/20261025_0400_restore_membership_rpcs.sql
--   supabase/migrations/20261025_0500_restore_reminder_rpcs.sql
--   supabase/migrations/20261025_0600_restore_mcp_and_model_rpcs.sql
--   supabase/migrations/20261025_0700_restore_profile_and_history_rpcs.sql
--   supabase/migrations/20261025_0800_restore_handwritten_rpcs.sql
--
-- SQL Editor 会在一个事务里执行整段：全部成功才提交，任一句报错则整体回滚。
-- 若报错，请把错误信息发回，我来修。
-- ============================================================================

-- 预检：确保 pgvector 所在 schema 存在（上游部分函数用 search_path = ..., extensions）
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_namespace WHERE nspname = 'extensions') THEN
    EXECUTE 'CREATE SCHEMA extensions';
    EXECUTE 'GRANT USAGE ON SCHEMA extensions TO postgres, anon, authenticated, service_role';
  END IF;
END
$$;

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


-- ============================================================
-- 社区：投票 / 举报 / 浏览计数 / 记录置顶
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0200_restore_community_rpcs.sql
-- ============================================================

-- 来源：20260409_140500_full_atomicity_repairs.sql
CREATE OR REPLACE FUNCTION public.toggle_community_vote(
  p_target_type text,
  p_target_id uuid,
  p_vote_type text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_existing public.community_votes;
  v_vote text;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF p_target_type NOT IN ('post', 'comment') THEN
    RAISE EXCEPTION 'invalid target_type' USING ERRCODE = '22023';
  END IF;

  IF p_vote_type NOT IN ('up', 'down') THEN
    RAISE EXCEPTION 'invalid vote_type' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtextextended(format('community-vote:%s:%s:%s', v_user_id, p_target_type, p_target_id), 0)
  );

  SELECT *
  INTO v_existing
  FROM public.community_votes
  WHERE user_id = v_user_id
    AND target_type = p_target_type
    AND target_id = p_target_id
  FOR UPDATE;

  IF v_existing.id IS NULL THEN
    INSERT INTO public.community_votes (
      user_id,
      target_type,
      target_id,
      vote_type
    )
    VALUES (
      v_user_id,
      p_target_type,
      p_target_id,
      p_vote_type
    )
    RETURNING vote_type
    INTO v_vote;
  ELSIF v_existing.vote_type = p_vote_type THEN
    DELETE FROM public.community_votes
    WHERE id = v_existing.id;

    v_vote := NULL;
  ELSE
    UPDATE public.community_votes
    SET vote_type = p_vote_type
    WHERE id = v_existing.id
    RETURNING vote_type
    INTO v_vote;
  END IF;

  RETURN jsonb_build_object(
    'status', 'ok',
    'vote', v_vote
  );
END;
$$;
REVOKE ALL ON FUNCTION public.toggle_community_vote(text, uuid, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.toggle_community_vote(text, uuid, text) TO authenticated, service_role;

-- 来源：20260409_000100_remaining_atomicity_rpcs.sql
CREATE OR REPLACE FUNCTION public.submit_community_report_and_notify(
  p_target_type text,
  p_target_id uuid,
  p_reason text,
  p_description text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_report public.community_reports;
  v_user_id uuid := auth.uid();
  v_post_id uuid;
  v_link text := format('/community/%s', p_target_id);
  v_content text := format('目标类型：%s，原因：%s', p_target_type, p_reason);
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.community_reports (
    reporter_id,
    target_type,
    target_id,
    reason,
    description
  )
  VALUES (
    v_user_id,
    p_target_type,
    p_target_id,
    p_reason,
    NULLIF(p_description, '')
  )
  RETURNING *
  INTO v_report;

  IF p_target_type = 'comment' THEN
    SELECT post_id
    INTO v_post_id
    FROM public.community_comments
    WHERE id = p_target_id;

    IF v_post_id IS NOT NULL THEN
      v_link := format('/community/%s', v_post_id);
    END IF;
  END IF;

  IF NULLIF(p_description, '') IS NOT NULL THEN
    v_content := v_content || '，描述：' || p_description;
  END IF;

  INSERT INTO public.notifications (
    user_id,
    type,
    title,
    content,
    link
  )
  SELECT
    u.id,
    'system',
    '有新的社区举报',
    v_content,
    v_link
  FROM public.users u
  LEFT JOIN public.user_settings s
    ON s.user_id = u.id
  WHERE u.is_admin = true
    AND COALESCE(s.notifications_enabled, true)
    AND COALESCE(s.notify_site, true);

  RETURN jsonb_build_object(
    'status', 'ok',
    'report', to_jsonb(v_report)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.submit_community_report_and_notify(text, uuid, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.submit_community_report_and_notify(text, uuid, text, text) TO authenticated, service_role;

-- 来源：20260409_140500_full_atomicity_repairs.sql
CREATE OR REPLACE FUNCTION public.toggle_ming_record_pin(
  p_record_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_record public.ming_records;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  UPDATE public.ming_records
  SET
    is_pinned = NOT COALESCE(is_pinned, false),
    updated_at = now()
  WHERE id = p_record_id
    AND user_id = auth.uid()
  RETURNING *
  INTO v_record;

  IF v_record.id IS NULL THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;

  RETURN jsonb_build_object(
    'status', 'ok',
    'record', to_jsonb(v_record)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.toggle_ming_record_pin(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.toggle_ming_record_pin(uuid) TO authenticated, service_role;


-- ============================================================
-- 知识库：检索 / 条目替换 / 归档 / 向量批量更新
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0300_restore_knowledge_rpcs.sql
-- ============================================================

-- 来源：20261002_100000_fix_knowledge_search_contracts.sql
CREATE OR REPLACE FUNCTION public.search_knowledge_fts(
    p_query TEXT,
    p_kb_ids UUID[] DEFAULT NULL,
    p_limit INT DEFAULT 20,
    p_config TEXT DEFAULT 'simple'
)
RETURNS TABLE (id UUID, kb_id UUID, content TEXT, metadata JSONB, rank REAL)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
    v_user_id UUID;
    v_safe_config regconfig;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    v_safe_config := CASE
        WHEN p_config = 'english' THEN 'pg_catalog.english'::regconfig
        ELSE 'pg_catalog.simple'::regconfig
    END;

    RETURN QUERY
    SELECT e.id, e.kb_id, e.content, e.metadata,
        ts_rank(to_tsvector(v_safe_config, e.content), plainto_tsquery(v_safe_config, p_query))
    FROM public.knowledge_entries e
    JOIN public.knowledge_bases kb ON e.kb_id = kb.id
    WHERE kb.user_id = v_user_id
      AND (p_kb_ids IS NULL OR e.kb_id = ANY(p_kb_ids))
      AND to_tsvector(v_safe_config, e.content) @@ plainto_tsquery(v_safe_config, p_query)
    ORDER BY 5 DESC
    LIMIT p_limit;
END;
$$;
REVOKE ALL ON FUNCTION public.search_knowledge_fts(TEXT, UUID[], INT, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.search_knowledge_fts(TEXT, UUID[], INT, TEXT) TO authenticated, service_role;

-- 来源：20261002_100000_fix_knowledge_search_contracts.sql
CREATE OR REPLACE FUNCTION public.search_knowledge_trigram(
    p_query TEXT,
    p_kb_ids UUID[] DEFAULT NULL,
    p_limit INT DEFAULT 20,
    p_threshold REAL DEFAULT 0.3
)
RETURNS TABLE (id UUID, kb_id UUID, content TEXT, metadata JSONB, similarity REAL)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
    v_user_id UUID;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    RETURN QUERY
    SELECT e.id, e.kb_id, e.content, e.metadata, similarity(e.content, p_query)
    FROM public.knowledge_entries e
    JOIN public.knowledge_bases kb ON e.kb_id = kb.id
    WHERE kb.user_id = v_user_id
      AND (p_kb_ids IS NULL OR e.kb_id = ANY(p_kb_ids))
      AND similarity(e.content, p_query) > p_threshold
    ORDER BY 5 DESC
    LIMIT p_limit;
END;
$$;
REVOKE ALL ON FUNCTION public.search_knowledge_trigram(TEXT, UUID[], INT, REAL) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.search_knowledge_trigram(TEXT, UUID[], INT, REAL) TO authenticated, service_role;

-- 来源：20261002_100000_fix_knowledge_search_contracts.sql
CREATE OR REPLACE FUNCTION public.search_knowledge_vector(
    p_query_vector float8[],
    p_kb_ids UUID[] DEFAULT NULL,
    p_limit INT DEFAULT 20,
    p_dim INT DEFAULT 1536
)
RETURNS TABLE (id UUID, kb_id UUID, content TEXT, metadata JSONB, distance REAL)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = pg_catalog, public, extensions
AS $$
DECLARE
    v_user_id UUID;
BEGIN
    v_user_id := auth.uid();
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Not authenticated';
    END IF;

    IF array_length(p_query_vector, 1) != p_dim THEN
        RAISE EXCEPTION 'Query vector dimension (%) does not match p_dim (%)',
            array_length(p_query_vector, 1), p_dim;
    END IF;

    RETURN QUERY EXECUTE format('
        SELECT e.id, e.kb_id, e.content, e.metadata,
            (e.content_vector::vector(%s) <=> $1::vector(%s))::real AS distance
        FROM public.knowledge_entries e
        JOIN public.knowledge_bases kb ON e.kb_id = kb.id
        WHERE kb.user_id = $2
          AND ($3 IS NULL OR e.kb_id = ANY($3))
          AND e.content_vector IS NOT NULL
          AND (e.metadata->>''embedding_dim'')::int = $4
        ORDER BY distance ASC
        LIMIT $5
    ', p_dim, p_dim)
    USING p_query_vector::vector, v_user_id, p_kb_ids, p_dim, p_limit;
END;
$$;
REVOKE ALL ON FUNCTION public.search_knowledge_vector(float8[], UUID[], INT, INT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.search_knowledge_vector(float8[], UUID[], INT, INT) TO authenticated, service_role;

-- 来源：20260408_z_remaining_transactional_multi_write_rpcs.sql
CREATE OR REPLACE FUNCTION public.kb_replace_source_entries(
  p_kb_id uuid,
  p_source_type text,
  p_source_id text,
  p_entries jsonb,
  p_archive boolean DEFAULT false,
  p_user_id uuid DEFAULT NULL
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor_user_id uuid;
  v_rows integer := 0;
BEGIN
  IF COALESCE(jsonb_typeof(p_entries), 'null') <> 'array' THEN
    RAISE EXCEPTION 'entries must be an array' USING ERRCODE = '22023';
  END IF;

  IF auth.role() = 'service_role' THEN
    v_actor_user_id := p_user_id;
    IF v_actor_user_id IS NULL THEN
      RAISE EXCEPTION 'user required for service role' USING ERRCODE = '22023';
    END IF;
  ELSIF auth.uid() IS NOT NULL THEN
    v_actor_user_id := auth.uid();
  ELSE
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.knowledge_bases
    WHERE id = p_kb_id
      AND user_id = v_actor_user_id
  ) THEN
    RAISE EXCEPTION 'knowledge base not found' USING ERRCODE = '42501';
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtext(p_kb_id::text),
    hashtext(p_source_type || ':' || p_source_id)
  );

  DELETE FROM public.knowledge_entries
  WHERE kb_id = p_kb_id
    AND source_type = p_source_type
    AND source_id = p_source_id
    AND chunk_index >= jsonb_array_length(p_entries);

  INSERT INTO public.knowledge_entries (
    kb_id,
    content,
    content_vector,
    source_type,
    source_id,
    chunk_index,
    metadata
  )
  SELECT
    p_kb_id,
    entry_row.content,
    NULL,
    p_source_type,
    p_source_id,
    entry_row.chunk_index,
    COALESCE(entry_row.metadata, '{}'::jsonb)
  FROM jsonb_to_recordset(p_entries) AS entry_row(
    content text,
    chunk_index integer,
    metadata jsonb
  )
  ON CONFLICT (kb_id, source_type, source_id, chunk_index) DO UPDATE
  SET
    content = EXCLUDED.content,
    content_vector = NULL,
    metadata = EXCLUDED.metadata;

  GET DIAGNOSTICS v_rows = ROW_COUNT;

  IF p_archive THEN
    INSERT INTO public.archived_sources (
      user_id,
      kb_id,
      source_type,
      source_id
    )
    VALUES (
      v_actor_user_id,
      p_kb_id,
      p_source_type,
      p_source_id
    )
    ON CONFLICT (source_type, source_id, kb_id) DO UPDATE
    SET user_id = EXCLUDED.user_id;
  END IF;

  RETURN v_rows;
END;
$$;
REVOKE ALL ON FUNCTION public.kb_replace_source_entries(uuid, text, text, jsonb, boolean, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.kb_replace_source_entries(uuid, text, text, jsonb, boolean, uuid) TO authenticated, service_role;

-- 来源：20260408_z_remaining_transactional_multi_write_rpcs.sql
CREATE OR REPLACE FUNCTION public.kb_unarchive_source_as_service(
  p_user_id uuid,
  p_kb_id uuid,
  p_source_type text,
  p_source_id text
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.knowledge_bases
    WHERE id = p_kb_id
      AND user_id = p_user_id
  ) THEN
    RETURN false;
  END IF;

  PERFORM pg_advisory_xact_lock(
    hashtext(p_kb_id::text),
    hashtext(p_source_type || ':' || p_source_id)
  );

  DELETE FROM public.knowledge_entries
  WHERE kb_id = p_kb_id
    AND source_type = p_source_type
    AND source_id = p_source_id;

  DELETE FROM public.archived_sources
  WHERE user_id = p_user_id
    AND kb_id = p_kb_id
    AND source_type = p_source_type
    AND source_id = p_source_id;

  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.kb_unarchive_source_as_service(uuid, uuid, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.kb_unarchive_source_as_service(uuid, uuid, text, text) TO authenticated, service_role;

-- 来源：20260409_140500_full_atomicity_repairs.sql
CREATE OR REPLACE FUNCTION public.create_knowledge_base_with_limit(
  p_user_id uuid,
  p_name text,
  p_description text DEFAULT NULL,
  p_weight text DEFAULT 'normal',
  p_limit integer DEFAULT 3
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_existing_count integer;
  v_kb public.knowledge_bases;
BEGIN
  IF auth.uid() IS NULL OR auth.uid() <> p_user_id THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF p_limit <= 0 THEN
    RAISE EXCEPTION 'invalid limit' USING ERRCODE = '22023';
  END IF;

  PERFORM pg_advisory_xact_lock(hashtextextended(format('knowledge-base:%s', p_user_id), 0));

  SELECT COUNT(*)
  INTO v_existing_count
  FROM public.knowledge_bases
  WHERE user_id = p_user_id;

  IF v_existing_count >= p_limit THEN
    RETURN jsonb_build_object('status', 'limit_reached');
  END IF;

  INSERT INTO public.knowledge_bases (
    user_id,
    name,
    description,
    weight
  )
  VALUES (
    p_user_id,
    p_name,
    p_description,
    p_weight
  )
  RETURNING *
  INTO v_kb;

  RETURN jsonb_build_object(
    'status', 'ok',
    'knowledge_base', to_jsonb(v_kb)
  );
END;
$$;
REVOKE ALL ON FUNCTION public.create_knowledge_base_with_limit(uuid, text, text, text, integer) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.create_knowledge_base_with_limit(uuid, text, text, text, integer) TO authenticated, service_role;

-- 来源：20260411_104200_restore_batch_update_vectors_as_service.sql
CREATE OR REPLACE FUNCTION public.batch_update_vectors_as_service(
    p_updates JSONB,
    p_user_id UUID,
    p_expected_dim INT DEFAULT 1536,
    p_force_overwrite BOOLEAN DEFAULT FALSE
)
RETURNS TABLE (
    updated_count INT,
    skipped_count INT,
    already_exists_count INT,
    error_details JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
    v_update JSONB;
    v_entry_id UUID;
    v_vector_jsonb JSONB;
    v_vector_arr float8[];
    v_vector vector;
    v_updated INT := 0;
    v_skipped INT := 0;
    v_already_exists INT := 0;
    v_errors JSONB := '[]'::jsonb;
    v_dim INT;
    v_elem JSONB;
    v_elem_text TEXT;
    v_elem_type TEXT;
    v_has_invalid_elem BOOLEAN;
    v_invalid_elem_info TEXT;
    v_ord INT;
BEGIN
    IF auth.role() != 'service_role' THEN
        IF NOT public.is_admin_user() THEN
            RAISE EXCEPTION 'Unauthorized';
        END IF;
    END IF;

    IF p_user_id IS NULL THEN
        RAISE EXCEPTION 'p_user_id is required';
    END IF;

    FOR v_update IN SELECT * FROM jsonb_array_elements(p_updates)
    LOOP
        v_entry_id := (v_update->>'id')::uuid;
        v_vector_jsonb := v_update->'content_vector';

        IF v_vector_jsonb IS NULL THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'content_vector is NULL');
            CONTINUE;
        END IF;

        IF jsonb_typeof(v_vector_jsonb) = 'null' THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'content_vector is JSON null');
            CONTINUE;
        END IF;

        IF jsonb_typeof(v_vector_jsonb) != 'array' THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object(
                'id', v_entry_id,
                'reason', 'content_vector is not an array',
                'actual_type', jsonb_typeof(v_vector_jsonb)
            );
            CONTINUE;
        END IF;

        IF jsonb_array_length(v_vector_jsonb) = 0 THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'content_vector is empty array');
            CONTINUE;
        END IF;

        v_has_invalid_elem := FALSE;
        v_invalid_elem_info := NULL;
        v_ord := 0;

        FOR v_elem IN SELECT value FROM jsonb_array_elements(v_vector_jsonb)
        LOOP
            v_ord := v_ord + 1;
            v_elem_type := jsonb_typeof(v_elem);

            IF v_elem_type = 'null' THEN
                v_has_invalid_elem := TRUE;
                v_invalid_elem_info := format('element[%s] is null', v_ord - 1);
                EXIT;
            END IF;

            IF v_elem_type NOT IN ('number') THEN
                v_has_invalid_elem := TRUE;
                v_invalid_elem_info := format('element[%s] is %s, expected number', v_ord - 1, v_elem_type);
                EXIT;
            END IF;

            v_elem_text := v_elem::text;
            IF v_elem_text IN ('NaN', 'Infinity', '-Infinity', 'null')
               OR v_elem_text !~ '^-?[0-9]+\\.?[0-9]*([eE][+-]?[0-9]+)?$' THEN
                v_has_invalid_elem := TRUE;
                v_invalid_elem_info := format('element[%s] is invalid: %s', v_ord - 1, v_elem_text);
                EXIT;
            END IF;
        END LOOP;

        IF v_has_invalid_elem THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object(
                'id', v_entry_id,
                'reason', 'invalid_element',
                'detail', v_invalid_elem_info
            );
            CONTINUE;
        END IF;

        SELECT array_agg(t.val::float8 ORDER BY t.ord)
        INTO v_vector_arr
        FROM jsonb_array_elements_text(v_vector_jsonb) WITH ORDINALITY AS t(val, ord);

        IF EXISTS (SELECT 1 FROM unnest(v_vector_arr) AS x WHERE NOT isfinite(x)) THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'vector contains non-finite values');
            CONTINUE;
        END IF;

        v_dim := array_length(v_vector_arr, 1);
        IF v_dim != p_expected_dim THEN
            v_skipped := v_skipped + 1;
            v_errors := v_errors || jsonb_build_object(
                'id', v_entry_id,
                'reason', 'dimension mismatch',
                'expected', p_expected_dim,
                'actual', v_dim
            );
            CONTINUE;
        END IF;

        v_vector := v_vector_arr::vector;

        IF p_force_overwrite THEN
            UPDATE public.knowledge_entries e
            SET
                content_vector = v_vector,
                metadata = e.metadata || COALESCE(v_update->'metadata', '{}'::jsonb)
            FROM public.knowledge_bases kb
            WHERE e.id = v_entry_id
              AND e.kb_id = kb.id
              AND kb.user_id = p_user_id;
        ELSE
            UPDATE public.knowledge_entries e
            SET
                content_vector = v_vector,
                metadata = e.metadata || COALESCE(v_update->'metadata', '{}'::jsonb)
            FROM public.knowledge_bases kb
            WHERE e.id = v_entry_id
              AND e.kb_id = kb.id
              AND kb.user_id = p_user_id
              AND e.content_vector IS NULL;
        END IF;

        IF FOUND THEN
            v_updated := v_updated + 1;
        ELSE
            IF NOT p_force_overwrite AND EXISTS (
                SELECT 1 FROM public.knowledge_entries e
                JOIN public.knowledge_bases kb ON e.kb_id = kb.id
                WHERE e.id = v_entry_id
                  AND kb.user_id = p_user_id
                  AND e.content_vector IS NOT NULL
            ) THEN
                v_already_exists := v_already_exists + 1;
            ELSE
                v_skipped := v_skipped + 1;
                v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'entry not found or not owned');
            END IF;
        END IF;
    END LOOP;

    RETURN QUERY SELECT v_updated, v_skipped, v_already_exists, v_errors;
END;
$$;
REVOKE ALL ON FUNCTION public.batch_update_vectors_as_service(JSONB, UUID, INT, BOOLEAN) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.batch_update_vectors_as_service(JSONB, UUID, INT, BOOLEAN) TO authenticated, service_role;


-- ============================================================
-- 会员 / 签到 / 激活码
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0400_restore_membership_rpcs.sql
-- ============================================================

-- 来源：20260410_141500_checkin_overcap_drop_user_achievements.sql
CREATE OR REPLACE FUNCTION public.perform_daily_checkin_as_service(
  p_user_id uuid
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_today date := current_date;
  v_current_credits integer := 0;
  v_new_credits integer := 0;
  v_membership text := 'free';
  v_membership_expires_at timestamptz;
  v_effective_membership text := 'free';
  v_credit_limit integer := 10;
  v_base_reward integer := 1;
  v_reward_credits integer := 0;
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  SELECT
    COALESCE(ai_chat_count, 0),
    COALESCE(membership, 'free'),
    membership_expires_at
  INTO
    v_current_credits,
    v_membership,
    v_membership_expires_at
  FROM public.users
  WHERE id = p_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'user_not_found');
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.daily_checkins
    WHERE user_id = p_user_id
      AND checkin_date = v_today
  ) THEN
    RETURN jsonb_build_object(
      'status', 'already_checked_in',
      'reward_credits', 0
    );
  END IF;

  IF v_membership IN ('plus', 'pro')
    AND v_membership_expires_at IS NOT NULL
    AND v_membership_expires_at > now() THEN
    v_effective_membership := v_membership;
  END IF;

  v_credit_limit := public.membership_credit_limit(v_effective_membership);

  IF v_current_credits >= v_credit_limit THEN
    RETURN jsonb_build_object(
      'status', 'credit_cap_reached',
      'reward_credits', 0,
      'credits', v_current_credits,
      'credit_limit', v_credit_limit
    );
  END IF;

  v_base_reward := FLOOR(random() * 3)::integer + 1;
  v_reward_credits := CASE v_effective_membership
    WHEN 'pro' THEN v_base_reward * 3
    WHEN 'plus' THEN v_base_reward * 2
    ELSE v_base_reward
  END;
  v_new_credits := v_current_credits + v_reward_credits;

  INSERT INTO public.daily_checkins (
    user_id,
    checkin_date,
    reward_credits
  ) VALUES (
    p_user_id,
    v_today,
    v_reward_credits
  );

  UPDATE public.users
  SET
    ai_chat_count = v_new_credits,
    updated_at = now()
  WHERE id = p_user_id;

  PERFORM public.record_credit_transaction(
    p_user_id,
    v_reward_credits,
    'earn',
    'checkin',
    v_new_credits,
    'daily_checkin',
    v_today::text,
    format('每日签到 +%s 积分', v_reward_credits),
    jsonb_build_object('membership', v_effective_membership, 'base_reward', v_base_reward)
  );

  RETURN jsonb_build_object(
    'status', 'ok',
    'reward_credits', v_reward_credits,
    'credits', v_new_credits,
    'membership', v_effective_membership,
    'credit_limit', v_credit_limit
  );
EXCEPTION
  WHEN unique_violation THEN
    RETURN jsonb_build_object(
      'status', 'already_checked_in',
      'reward_credits', 0
    );
END;
$$;
REVOKE ALL ON FUNCTION public.perform_daily_checkin_as_service(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.perform_daily_checkin_as_service(uuid) TO authenticated, service_role;

-- 来源：20260410_103000_fix_linuxdo_claim_concurrency.sql
CREATE OR REPLACE FUNCTION public.claim_linuxdo_membership_as_service(
  p_user_id uuid,
  p_plan_id text,
  p_trust_level integer,
  p_provider_user_id text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_last_claim_at timestamptz;
  v_current_membership text;
  v_current_membership_expires_at timestamptz;
  v_effective_membership text := 'free';
  v_next_expires_at timestamptz;
  v_now timestamptz := now();
BEGIN
  IF auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF p_plan_id NOT IN ('plus', 'pro') THEN
    RETURN jsonb_build_object('status', 'invalid_plan');
  END IF;

  -- Serialize per-user monthly claims so the cooldown check and grant write
  -- happen inside the same critical section.
  PERFORM pg_advisory_xact_lock(hashtextextended('linuxdo_monthly_claim:' || p_user_id::text, 0));

  SELECT used_at
  INTO v_last_claim_at
  FROM public.activation_keys
  WHERE used_by = p_user_id
    AND key_type = 'membership'
    AND source = 'linuxdo_monthly'
  ORDER BY used_at DESC
  LIMIT 1;

  IF v_last_claim_at IS NOT NULL AND v_last_claim_at > v_now - INTERVAL '30 days' THEN
    RETURN jsonb_build_object(
      'status', 'cooldown',
      'next_available_at', v_last_claim_at + INTERVAL '30 days'
    );
  END IF;

  SELECT membership, membership_expires_at
  INTO v_current_membership, v_current_membership_expires_at
  FROM public.users
  WHERE id = p_user_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('status', 'user_not_found');
  END IF;

  IF v_current_membership IN ('plus', 'pro')
    AND v_current_membership_expires_at IS NOT NULL
    AND v_current_membership_expires_at > v_now THEN
    v_effective_membership := v_current_membership;
  END IF;

  IF public.membership_rank(v_effective_membership) > public.membership_rank(p_plan_id) THEN
    RETURN jsonb_build_object(
      'status', 'lower_tier_ignored',
      'membership', v_effective_membership,
      'expires_at', v_current_membership_expires_at
    );
  END IF;

  IF public.membership_rank(v_effective_membership) = public.membership_rank(p_plan_id)
    AND v_effective_membership <> 'free'
    AND v_current_membership_expires_at IS NOT NULL
    AND v_current_membership_expires_at > v_now THEN
    v_next_expires_at := v_current_membership_expires_at + INTERVAL '30 days';
  ELSE
    v_next_expires_at := v_now + INTERVAL '30 days';
  END IF;

  INSERT INTO public.activation_keys (
    key_code,
    key_type,
    membership_type,
    is_used,
    used_by,
    used_at,
    created_by,
    source,
    metadata
  )
  VALUES (
    'sk-auto-' || replace(gen_random_uuid()::text, '-', ''),
    'membership',
    p_plan_id,
    true,
    p_user_id,
    v_now,
    p_user_id,
    'linuxdo_monthly',
    jsonb_build_object(
      'trust_level', p_trust_level,
      'provider_user_id', p_provider_user_id
    )
  );

  UPDATE public.users
  SET
    membership = p_plan_id,
    membership_expires_at = v_next_expires_at,
    updated_at = now()
  WHERE id = p_user_id;

  RETURN jsonb_build_object(
    'status', 'ok',
    'membership', p_plan_id,
    'expires_at', v_next_expires_at
  );
END;
$$;
REVOKE ALL ON FUNCTION public.claim_linuxdo_membership_as_service(uuid, text, integer, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.claim_linuxdo_membership_as_service(uuid, text, integer, text) TO authenticated, service_role;

-- 来源：20260409_235900_membership_credit_redesign.sql
CREATE OR REPLACE FUNCTION public.activate_key_as_service(
    p_user_id UUID,
    p_key_code TEXT
)
RETURNS TABLE (
    success BOOLEAN,
    error TEXT,
    key_type TEXT,
    membership_type TEXT,
    credits_amount INT
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_key activation_keys%ROWTYPE;
    v_current_credits INT;
    v_new_credits INT;
    v_current_membership text;
    v_current_membership_expires_at timestamptz;
    v_effective_membership text;
    v_next_expires_at timestamptz;
    v_now timestamptz := now();
BEGIN
    IF auth.role() <> 'service_role' THEN
        RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
    END IF;

    IF p_key_code IS NULL OR length(trim(p_key_code)) = 0 THEN
        RETURN QUERY SELECT false, '激活码不能为空', NULL, NULL, NULL;
        RETURN;
    END IF;

    SELECT * INTO v_key
    FROM public.activation_keys
    WHERE key_code = p_key_code
    FOR UPDATE;

    IF NOT FOUND THEN
        RETURN QUERY SELECT false, '激活码不存在', NULL, NULL, NULL;
        RETURN;
    END IF;

    IF v_key.is_used THEN
        RETURN QUERY SELECT false, '该激活码已被使用', v_key.key_type, v_key.membership_type, v_key.credits_amount;
        RETURN;
    END IF;

    IF v_key.key_type = 'membership' THEN
        IF v_key.membership_type NOT IN ('plus', 'pro') THEN
            RETURN QUERY SELECT false, '无效的会员类型', v_key.key_type, v_key.membership_type, NULL;
            RETURN;
        END IF;

        SELECT membership, membership_expires_at
        INTO v_current_membership, v_current_membership_expires_at
        FROM public.users
        WHERE id = p_user_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RETURN QUERY SELECT false, '获取用户信息失败', v_key.key_type, v_key.membership_type, NULL;
            RETURN;
        END IF;

        v_effective_membership := CASE
            WHEN v_current_membership IN ('plus', 'pro')
                AND v_current_membership_expires_at IS NOT NULL
                AND v_current_membership_expires_at > v_now
              THEN v_current_membership
            ELSE 'free'
        END;

        IF public.membership_rank(v_effective_membership) > public.membership_rank(v_key.membership_type) THEN
            RETURN QUERY SELECT false, '当前已有更高等级会员', v_key.key_type, v_key.membership_type, NULL;
            RETURN;
        END IF;

        IF public.membership_rank(v_effective_membership) = public.membership_rank(v_key.membership_type)
            AND v_effective_membership <> 'free'
            AND v_current_membership_expires_at IS NOT NULL
            AND v_current_membership_expires_at > v_now THEN
            v_next_expires_at := v_current_membership_expires_at + INTERVAL '30 days';
        ELSE
            v_next_expires_at := v_now + INTERVAL '30 days';
        END IF;

        UPDATE public.users
        SET
            membership = v_key.membership_type,
            membership_expires_at = v_next_expires_at,
            updated_at = now()
        WHERE id = p_user_id;
    ELSE
        IF COALESCE(v_key.credits_amount, 0) <= 0 THEN
            RETURN QUERY SELECT false, '无效的积分数量', v_key.key_type, NULL, NULL;
            RETURN;
        END IF;

        SELECT COALESCE(ai_chat_count, 0)
        INTO v_current_credits
        FROM public.users
        WHERE id = p_user_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RETURN QUERY SELECT false, '获取用户信息失败', v_key.key_type, NULL, NULL;
            RETURN;
        END IF;

        v_new_credits := v_current_credits + COALESCE(v_key.credits_amount, 0);

        UPDATE public.users
        SET
            ai_chat_count = v_new_credits,
            updated_at = now()
        WHERE id = p_user_id;

        PERFORM public.record_credit_transaction(
            p_user_id,
            COALESCE(v_key.credits_amount, 0),
            'earn',
            'activation_key',
            v_new_credits,
            'activation_key',
            v_key.id::text,
            format('激活码充值 +%s 积分', COALESCE(v_key.credits_amount, 0)),
            jsonb_build_object('key_source', COALESCE(v_key.source, 'admin'))
        );
    END IF;

    UPDATE public.activation_keys
    SET
        is_used = true,
        used_by = p_user_id,
        used_at = now()
    WHERE id = v_key.id AND is_used = false;

    IF NOT FOUND THEN
        RETURN QUERY SELECT false, '激活失败，请重试', v_key.key_type, v_key.membership_type, v_key.credits_amount;
        RETURN;
    END IF;

    RETURN QUERY SELECT true, NULL, v_key.key_type, v_key.membership_type, v_key.credits_amount;
END;
$$;
REVOKE ALL ON FUNCTION public.activate_key_as_service(UUID, TEXT) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.activate_key_as_service(UUID, TEXT) TO authenticated, service_role;

-- 来源：20260409_235900_membership_credit_redesign.sql
CREATE OR REPLACE FUNCTION public.membership_rank(p_plan_id text)
RETURNS integer
LANGUAGE sql
IMMUTABLE
SET search_path = public
AS $$
  SELECT CASE p_plan_id
    WHEN 'pro' THEN 2
    WHEN 'plus' THEN 1
    ELSE 0
  END
$$;
REVOKE ALL ON FUNCTION public.membership_rank(text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.membership_rank(text) TO authenticated, service_role;


-- ============================================================
-- 提醒调度
--
-- 背景：本项目的线上 Supabase 缺少这批事务化 RPC（代码在 src/ 中通过 .rpc() 调用），
-- 导致 AI 分析落库、社区投票、知识库检索等写路径报「保存结果失败」。
-- 定义取自上游 hhszzzz/taibu 与本 fork 代码基线同期的 migration，签名与 src/ 调用点逐一核对过。
-- 阶段：20261025_0500_restore_reminder_rpcs.sql
-- ============================================================

-- 来源：20260409_140500_full_atomicity_repairs.sql
CREATE OR REPLACE FUNCTION public.schedule_reminder_if_absent_as_service(
  p_user_id uuid,
  p_reminder_type text,
  p_scheduled_for timestamptz,
  p_content jsonb
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_inserted_id uuid;
BEGIN
  IF NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  INSERT INTO public.scheduled_reminders (
    user_id,
    reminder_type,
    scheduled_for,
    content
  )
  VALUES (
    p_user_id,
    p_reminder_type,
    p_scheduled_for,
    p_content
  )
  ON CONFLICT (user_id, reminder_type, scheduled_for) DO NOTHING
  RETURNING id
  INTO v_inserted_id;

  RETURN v_inserted_id IS NOT NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.schedule_reminder_if_absent_as_service(uuid, text, timestamptz, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.schedule_reminder_if_absent_as_service(uuid, text, timestamptz, jsonb) TO authenticated, service_role;

-- 来源：20260409_000100_remaining_atomicity_rpcs.sql
CREATE OR REPLACE FUNCTION public.process_scheduled_reminder_delivery_as_service(
  p_reminder_id uuid,
  p_stale_before timestamptz,
  p_notification_title text,
  p_notification_content text,
  p_notification_link text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_claimed public.scheduled_reminders;
  v_claimed_at timestamptz := now();
  v_should_notify boolean := false;
BEGIN
  IF NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  UPDATE public.scheduled_reminders
  SET sent_at = v_claimed_at
  WHERE id = p_reminder_id
    AND sent = false
    AND (sent_at IS NULL OR sent_at <= p_stale_before)
  RETURNING *
  INTO v_claimed;

  IF v_claimed.id IS NULL THEN
    RETURN jsonb_build_object('status', 'not_claimed');
  END IF;

  SELECT
    COALESCE(rs.enabled, false)
    AND COALESCE(rs.notify_site, false)
    AND COALESCE(us.notifications_enabled, true)
    AND COALESCE(us.notify_site, true)
  INTO v_should_notify
  FROM (SELECT 1) seed
  LEFT JOIN public.reminder_subscriptions rs
    ON rs.user_id = v_claimed.user_id
   AND rs.reminder_type = v_claimed.reminder_type
  LEFT JOIN public.user_settings us
    ON us.user_id = v_claimed.user_id;

  IF NOT v_should_notify THEN
    UPDATE public.scheduled_reminders
    SET
      sent = true,
      sent_at = v_claimed_at
    WHERE id = v_claimed.id
      AND sent = false
      AND sent_at = v_claimed_at;

    RETURN jsonb_build_object('status', 'skipped');
  END IF;

  INSERT INTO public.notifications (
    user_id,
    type,
    title,
    content,
    link
  )
  VALUES (
    v_claimed.user_id,
    'system',
    p_notification_title,
    p_notification_content,
    p_notification_link
  );

  UPDATE public.scheduled_reminders
  SET
    sent = true,
    sent_at = v_claimed_at
  WHERE id = v_claimed.id
    AND sent = false
    AND sent_at = v_claimed_at;

  RETURN jsonb_build_object('status', 'sent');
END;
$$;
REVOKE ALL ON FUNCTION public.process_scheduled_reminder_delivery_as_service(uuid, timestamptz, text, text, text) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.process_scheduled_reminder_delivery_as_service(uuid, timestamptz, text, text, text) TO authenticated, service_role;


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


-- ============================================================
-- 手写补齐：上游仓库同样缺失定义的 7 个 RPC
--
-- 这 7 个函数在 src/ 中有调用点，但上游 hhszzzz/taibu 的 migration 里也没有
-- CREATE 语句（上游同样是在 Dashboard 里手工建的，只随仓库带下了 GRANT），
-- 因此这里按 src/ 的调用点签名与本 fork 的表结构手写实现。
--
-- 涉及调用点：
--   delete_conversation_graph         src/lib/chat/conversation-delete.ts
--   import_ming_records_and_notes     src/app/api/records/import/route.ts
--   increment_community_post_view_count src/app/api/community/posts/[id]/route.ts
--   batch_update_vectors              src/lib/knowledge-base/ingest.ts
--   check_vector_index_exists         src/lib/knowledge-base/vector-index.ts
--   admin_list_mcp_keys               src/lib/mcp-keys.ts
--   admin_demote_other_model_bindings src/app/api/admin/ai-models/[id]/sources/[sourceId]/route.ts
-- ============================================================

-- ------------------------------------------------------------
-- 删除会话（含消息、知识库条目、归档源）→ 返回 boolean
-- 注意：conversation_messages 对 conversations 是普通外键（无 ON DELETE CASCADE），
-- 必须先删消息再删会话，否则会触发外键约束错误。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_conversation_graph(
  p_conversation_id uuid
) RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_owner uuid;
BEGIN
  IF auth.uid() IS NULL AND auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  SELECT user_id
  INTO v_owner
  FROM public.conversations
  WHERE id = p_conversation_id
  FOR UPDATE;

  IF v_owner IS NULL THEN
    RETURN false;
  END IF;

  IF auth.uid() IS NOT NULL
    AND auth.uid() <> v_owner
    AND NOT public.is_admin_user()
  THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  DELETE FROM public.knowledge_entries
  WHERE source_type = 'conversation'
    AND source_id = p_conversation_id::text;

  DELETE FROM public.archived_sources
  WHERE source_type = 'conversation'
    AND source_id = p_conversation_id::text
    AND user_id = v_owner;

  DELETE FROM public.conversation_messages
  WHERE conversation_id = p_conversation_id;

  DELETE FROM public.conversations
  WHERE id = p_conversation_id
    AND user_id = v_owner;

  RETURN true;
END;
$$;
REVOKE ALL ON FUNCTION public.delete_conversation_graph(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.delete_conversation_graph(uuid) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 导入命理记录与小记（覆盖模式）→ 返回 {recordsImported, notesImported}
-- 入参形状与 /api/records/export 的导出行一致。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.import_ming_records_and_notes(
  p_records jsonb,
  p_notes jsonb
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_record jsonb;
  v_note jsonb;
  v_records_count integer := 0;
  v_notes_count integer := 0;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  IF COALESCE(jsonb_typeof(p_records), 'null') <> 'array'
     OR COALESCE(jsonb_typeof(p_notes), 'null') <> 'array'
  THEN
    RAISE EXCEPTION 'records and notes must be arrays' USING ERRCODE = '22023';
  END IF;

  -- 覆盖模式：先清空当前用户的旧数据
  DELETE FROM public.ming_records WHERE user_id = v_user_id;
  DELETE FROM public.ming_notes WHERE user_id = v_user_id;

  FOR v_record IN SELECT value FROM jsonb_array_elements(p_records)
  LOOP
    INSERT INTO public.ming_records (
      id, user_id, title, content, category, tags, event_date,
      related_chart_type, related_chart_id, is_pinned, created_at, updated_at
    ) VALUES (
      COALESCE(NULLIF(v_record ->> 'id', '')::uuid, gen_random_uuid()),
      v_user_id,
      COALESCE(NULLIF(v_record ->> 'title', ''), '未命名记录'),
      v_record ->> 'content',
      COALESCE(NULLIF(v_record ->> 'category', ''), 'general'),
      CASE
        WHEN jsonb_typeof(v_record -> 'tags') = 'array' THEN (v_record -> 'tags')::text[]
        ELSE '{}'::text[]
      END,
      NULLIF(v_record ->> 'event_date', '')::date,
      NULLIF(v_record ->> 'related_chart_type', ''),
      NULLIF(v_record ->> 'related_chart_id', '')::uuid,
      COALESCE((v_record ->> 'is_pinned')::boolean, false),
      COALESCE(NULLIF(v_record ->> 'created_at', '')::timestamptz, now()),
      COALESCE(NULLIF(v_record ->> 'updated_at', '')::timestamptz, now())
    );
    v_records_count := v_records_count + 1;
  END LOOP;

  FOR v_note IN SELECT value FROM jsonb_array_elements(p_notes)
  LOOP
    INSERT INTO public.ming_notes (
      id, user_id, note_date, content, mood, created_at
    ) VALUES (
      COALESCE(NULLIF(v_note ->> 'id', '')::uuid, gen_random_uuid()),
      v_user_id,
      COALESCE(NULLIF(v_note ->> 'note_date', '')::date, CURRENT_DATE),
      COALESCE(v_note ->> 'content', ''),
      NULLIF(v_note ->> 'mood', ''),
      COALESCE(NULLIF(v_note ->> 'created_at', '')::timestamptz, now())
    );
    v_notes_count := v_notes_count + 1;
  END LOOP;

  RETURN jsonb_build_object(
    'recordsImported', v_records_count,
    'notesImported', v_notes_count
  );
END;
$$;
REVOKE ALL ON FUNCTION public.import_ming_records_and_notes(jsonb, jsonb) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.import_ming_records_and_notes(jsonb, jsonb) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 社区帖子浏览计数 +1 → 返回最新计数
-- 调用方传参名为 post_id（无 p_ 前缀），签名需保持一致。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.increment_community_post_view_count(
  post_id uuid
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  UPDATE public.community_posts
  SET view_count = COALESCE(view_count, 0) + 1
  WHERE id = post_id
  RETURNING view_count INTO v_count;

  RETURN COALESCE(v_count, 0);
END;
$$;
REVOKE ALL ON FUNCTION public.increment_community_post_view_count(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.increment_community_post_view_count(uuid) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 批量写入知识库条目向量（用户维度，RLS 由 knowledge_bases.user_id 约束）
-- 逻辑与上游 batch_update_vectors_as_service 一致，仅去掉 p_user_id 参数，
-- 改为按 auth.uid()（管理员可跨用户）限定归属。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.batch_update_vectors(
  p_updates JSONB,
  p_expected_dim INT DEFAULT 1536,
  p_force_overwrite BOOLEAN DEFAULT FALSE
)
RETURNS TABLE (
  updated_count INT,
  skipped_count INT,
  already_exists_count INT,
  error_details JSONB
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_is_admin boolean;
  v_update JSONB;
  v_entry_id UUID;
  v_vector_jsonb JSONB;
  v_vector_arr float8[];
  v_vector vector;
  v_updated INT := 0;
  v_skipped INT := 0;
  v_already_exists INT := 0;
  v_errors JSONB := '[]'::jsonb;
  v_dim INT;
  v_elem JSONB;
  v_elem_text TEXT;
  v_elem_type TEXT;
  v_has_invalid_elem BOOLEAN;
  v_invalid_elem_info TEXT;
  v_ord INT;
BEGIN
  IF v_actor IS NULL AND auth.role() <> 'service_role' THEN
    RAISE EXCEPTION 'authentication required' USING ERRCODE = '42501';
  END IF;

  v_is_admin := (auth.role() = 'service_role') OR public.is_admin_user();

  IF COALESCE(jsonb_typeof(p_updates), 'null') <> 'array' THEN
    RAISE EXCEPTION 'updates must be an array' USING ERRCODE = '22023';
  END IF;

  FOR v_update IN SELECT * FROM jsonb_array_elements(p_updates)
  LOOP
    v_entry_id := (v_update ->> 'id')::uuid;
    v_vector_jsonb := v_update -> 'content_vector';

    IF v_vector_jsonb IS NULL OR jsonb_typeof(v_vector_jsonb) = 'null' THEN
      v_skipped := v_skipped + 1;
      v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'content_vector is NULL');
      CONTINUE;
    END IF;

    IF jsonb_typeof(v_vector_jsonb) <> 'array' THEN
      v_skipped := v_skipped + 1;
      v_errors := v_errors || jsonb_build_object(
        'id', v_entry_id,
        'reason', 'content_vector is not an array',
        'actual_type', jsonb_typeof(v_vector_jsonb)
      );
      CONTINUE;
    END IF;

    IF jsonb_array_length(v_vector_jsonb) = 0 THEN
      v_skipped := v_skipped + 1;
      v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'content_vector is empty array');
      CONTINUE;
    END IF;

    v_has_invalid_elem := FALSE;
    v_invalid_elem_info := NULL;
    v_ord := 0;

    FOR v_elem IN SELECT value FROM jsonb_array_elements(v_vector_jsonb)
    LOOP
      v_ord := v_ord + 1;
      v_elem_type := jsonb_typeof(v_elem);

      IF v_elem_type = 'null' THEN
        v_has_invalid_elem := TRUE;
        v_invalid_elem_info := format('element[%s] is null', v_ord - 1);
        EXIT;
      END IF;

      IF v_elem_type <> 'number' THEN
        v_has_invalid_elem := TRUE;
        v_invalid_elem_info := format('element[%s] is %s, expected number', v_ord - 1, v_elem_type);
        EXIT;
      END IF;

      v_elem_text := v_elem::text;
      IF v_elem_text IN ('NaN', 'Infinity', '-Infinity', 'null')
         OR v_elem_text !~ '^-?[0-9]+\.?[0-9]*([eE][+-]?[0-9]+)?$'
      THEN
        v_has_invalid_elem := TRUE;
        v_invalid_elem_info := format('element[%s] is invalid: %s', v_ord - 1, v_elem_text);
        EXIT;
      END IF;
    END LOOP;

    IF v_has_invalid_elem THEN
      v_skipped := v_skipped + 1;
      v_errors := v_errors || jsonb_build_object(
        'id', v_entry_id,
        'reason', 'invalid_element',
        'detail', v_invalid_elem_info
      );
      CONTINUE;
    END IF;

    SELECT array_agg(t.val::float8 ORDER BY t.ord)
    INTO v_vector_arr
    FROM jsonb_array_elements_text(v_vector_jsonb) WITH ORDINALITY AS t(val, ord);

    IF EXISTS (SELECT 1 FROM unnest(v_vector_arr) AS x WHERE NOT isfinite(x)) THEN
      v_skipped := v_skipped + 1;
      v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'vector contains non-finite values');
      CONTINUE;
    END IF;

    v_dim := array_length(v_vector_arr, 1);
    IF p_expected_dim IS NOT NULL AND v_dim <> p_expected_dim THEN
      v_skipped := v_skipped + 1;
      v_errors := v_errors || jsonb_build_object(
        'id', v_entry_id,
        'reason', 'dimension mismatch',
        'expected', p_expected_dim,
        'actual', v_dim
      );
      CONTINUE;
    END IF;

    v_vector := v_vector_arr::vector;

    IF p_force_overwrite THEN
      UPDATE public.knowledge_entries e
      SET
        content_vector = v_vector,
        metadata = e.metadata || COALESCE(v_update -> 'metadata', '{}'::jsonb)
      FROM public.knowledge_bases kb
      WHERE e.id = v_entry_id
        AND e.kb_id = kb.id
        AND (v_is_admin OR kb.user_id = v_actor);
    ELSE
      UPDATE public.knowledge_entries e
      SET
        content_vector = v_vector,
        metadata = e.metadata || COALESCE(v_update -> 'metadata', '{}'::jsonb)
      FROM public.knowledge_bases kb
      WHERE e.id = v_entry_id
        AND e.kb_id = kb.id
        AND (v_is_admin OR kb.user_id = v_actor)
        AND e.content_vector IS NULL;
    END IF;

    IF FOUND THEN
      v_updated := v_updated + 1;
    ELSE
      IF NOT p_force_overwrite AND EXISTS (
        SELECT 1 FROM public.knowledge_entries e
        JOIN public.knowledge_bases kb ON e.kb_id = kb.id
        WHERE e.id = v_entry_id
          AND (v_is_admin OR kb.user_id = v_actor)
          AND e.content_vector IS NOT NULL
      ) THEN
        v_already_exists := v_already_exists + 1;
      ELSE
        v_skipped := v_skipped + 1;
        v_errors := v_errors || jsonb_build_object('id', v_entry_id, 'reason', 'entry not found or not owned');
      END IF;
    END IF;
  END LOOP;

  RETURN QUERY SELECT v_updated, v_skipped, v_already_exists, v_errors;
END;
$$;
REVOKE ALL ON FUNCTION public.batch_update_vectors(jsonb, integer, boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.batch_update_vectors(jsonb, integer, boolean) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 检查 knowledge_entries.content_vector 上的向量索引是否存在
-- p_dim 传入时同时校验索引的向量维度；不传则只判断索引存在。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.check_vector_index_exists(
  p_dim INT DEFAULT NULL
) RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  v_indexdef TEXT;
  v_indexdim INT;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'vector') THEN
    RETURN false;
  END IF;

  FOR v_indexdef IN
    SELECT indexdef
    FROM pg_indexes
    WHERE schemaname = 'public'
      AND tablename = 'knowledge_entries'
      AND indexdef ILIKE '%content_vector%'
      AND (indexdef ILIKE '%ivfflat%' OR indexdef ILIKE '%hnsw%')
  LOOP
    IF p_dim IS NULL THEN
      RETURN true;
    END IF;

    BEGIN
      v_indexdim := substring(v_indexdef FROM 'vector\((\d+)\)')::INT;
    EXCEPTION WHEN OTHERS THEN
      v_indexdim := NULL;
    END;

    IF v_indexdim IS NOT NULL AND v_indexdim = p_dim THEN
      RETURN true;
    END IF;
  END LOOP;

  RETURN false;
END;
$$;
REVOKE ALL ON FUNCTION public.check_vector_index_exists(integer) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.check_vector_index_exists(integer) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 管理员列出全部 MCP Key（含用户邮箱与昵称）
-- 返回列与 src/lib/mcp-keys.ts 的 AdminListRow 对齐。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_list_mcp_keys(
  p_is_active boolean DEFAULT NULL
) RETURNS TABLE (
  id uuid,
  user_id uuid,
  key_code text,
  is_active boolean,
  is_banned boolean,
  created_at timestamptz,
  last_used_at timestamptz,
  user_email text,
  user_nickname text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
  IF auth.role() <> 'service_role' AND NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY
  SELECT
    k.id,
    k.user_id,
    k.key_code,
    k.is_active,
    k.is_banned,
    k.created_at,
    k.last_used_at,
    au.email::text,
    u.nickname
  FROM public.mcp_api_keys k
  LEFT JOIN auth.users au ON au.id = k.user_id
  LEFT JOIN public.users u ON u.id = k.user_id
  WHERE (p_is_active IS NULL OR k.is_active = p_is_active)
  ORDER BY k.created_at DESC;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_list_mcp_keys(boolean) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_mcp_keys(boolean) TO authenticated, service_role;

-- ------------------------------------------------------------
-- 激活某个绑定时，把同模型下其他绑定的优先级整体后移
-- 调用方随后会把目标绑定置为 priority = 0。
-- ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_demote_other_model_bindings(
  p_model_id uuid,
  p_source_id uuid
) RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
BEGIN
  IF auth.role() <> 'service_role' AND NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  UPDATE public.ai_model_gateway_bindings
  SET priority = COALESCE(priority, 0) + 1,
      updated_at = now()
  WHERE model_id = p_model_id
    AND id <> p_source_id;

  GET DIAGNOSTICS v_count = ROW_COUNT;
  RETURN v_count;
END;
$$;
REVOKE ALL ON FUNCTION public.admin_demote_other_model_bindings(uuid, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.admin_demote_other_model_bindings(uuid, uuid) TO authenticated, service_role;


-- ============================================================================
-- 自检：确认上面这些函数已存在于 public schema
-- ============================================================================
SELECT p.proname AS 函数名,
       pg_get_function_identity_arguments(p.oid) AS 参数签名
FROM pg_proc p
JOIN pg_namespace n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('activate_key_as_service', 'admin_demote_other_model_bindings', 'admin_list_mcp_keys', 'admin_revoke_mcp_key', 'admin_unban_mcp_key', 'batch_update_vectors', 'batch_update_vectors_as_service', 'check_vector_index_exists', 'claim_linuxdo_membership_as_service', 'create_conversation_with_messages', 'create_knowledge_base_with_limit', 'delete_conversation_graph', 'delete_history_item_and_conversation', 'import_ming_records_and_notes', 'increment_community_post_view_count', 'is_admin_user', 'kb_replace_source_entries', 'kb_unarchive_source_as_service', 'mcp_reset_key', 'membership_rank', 'perform_daily_checkin_as_service', 'process_scheduled_reminder_delivery_as_service', 'replace_conversation_messages', 'save_bazi_case_profile_as_service', 'schedule_reminder_if_absent_as_service', 'search_knowledge_fts', 'search_knowledge_trigram', 'search_knowledge_vector', 'submit_community_report_and_notify', 'toggle_community_vote', 'toggle_ming_record_pin', 'update_conversation_with_messages')
ORDER BY p.proname;
