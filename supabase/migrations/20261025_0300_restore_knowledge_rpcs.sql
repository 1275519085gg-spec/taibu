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
