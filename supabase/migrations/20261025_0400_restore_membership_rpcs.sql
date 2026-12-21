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
