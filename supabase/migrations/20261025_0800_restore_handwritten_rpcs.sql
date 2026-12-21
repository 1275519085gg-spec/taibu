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
