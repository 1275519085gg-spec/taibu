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
