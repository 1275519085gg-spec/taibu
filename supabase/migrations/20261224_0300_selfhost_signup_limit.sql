-- Durable per-IP public account creation limit for the admin-backed signup flow.
BEGIN;
CREATE OR REPLACE FUNCTION public.consume_signup_slot_as_admin(p_identifier text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
DECLARE
  v_count integer;
  v_started timestamptz;
  v_now timestamptz := now();
BEGIN
  IF auth.uid() IS NULL OR NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;
  IF p_identifier IS NULL OR length(p_identifier) NOT BETWEEN 3 AND 128 THEN
    RAISE EXCEPTION 'invalid signup identifier' USING ERRCODE = '22023';
  END IF;
  PERFORM pg_advisory_xact_lock(hashtext(p_identifier), hashtext('public-signup'));
  SELECT request_count, window_start INTO v_count, v_started
    FROM public.rate_limits WHERE identifier = p_identifier AND endpoint = 'public-signup'
    FOR UPDATE;
  IF NOT FOUND OR v_started <= v_now - interval '24 hours' THEN
    INSERT INTO public.rate_limits (identifier, endpoint, request_count, window_start)
      VALUES (p_identifier, 'public-signup', 1, v_now);
    RETURN jsonb_build_object('allowed', true, 'remaining', 9, 'reset_at', v_now + interval '24 hours');
  END IF;
  IF v_count >= 10 THEN
    RETURN jsonb_build_object('allowed', false, 'remaining', 0, 'reset_at', v_started + interval '24 hours');
  END IF;
  UPDATE public.rate_limits SET request_count = v_count + 1
    WHERE identifier = p_identifier AND endpoint = 'public-signup';
  RETURN jsonb_build_object('allowed', true, 'remaining', 9 - v_count, 'reset_at', v_started + interval '24 hours');
END;
$$;
REVOKE ALL ON FUNCTION public.consume_signup_slot_as_admin(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.consume_signup_slot_as_admin(text) TO authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
