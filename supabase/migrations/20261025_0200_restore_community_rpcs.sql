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
