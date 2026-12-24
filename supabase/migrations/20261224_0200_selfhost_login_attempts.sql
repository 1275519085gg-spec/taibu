-- The browser's protected password-login flow depends on these two RPCs.
-- Reuse login_attempts from init_schema.sql; index the bounded lookup window.
BEGIN;
CREATE INDEX IF NOT EXISTS login_attempts_email_time_idx ON public.login_attempts (email, attempt_at DESC);

CREATE OR REPLACE FUNCTION public.check_login_attempts(p_email text)
RETURNS TABLE (failed_count bigint)
LANGUAGE sql SECURITY DEFINER SET search_path = '' AS $$
  SELECT count(*) FROM public.login_attempts
  WHERE email = lower(btrim(p_email)) AND NOT success
    AND attempt_at > now() - interval '15 minutes';
$$;

CREATE OR REPLACE FUNCTION public.record_login_attempt(p_email text, p_success boolean)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  IF p_email IS NULL OR length(btrim(p_email)) NOT BETWEEN 3 AND 254 THEN
    RAISE EXCEPTION 'invalid email' USING ERRCODE = '22023';
  END IF;
  -- The caller is anonymous: an asserted success must never erase failures.
  -- Failed attempts expire naturally after the bounded 15-minute window.
  IF p_success IS FALSE THEN
    INSERT INTO public.login_attempts (email, success)
    VALUES (lower(btrim(p_email)), false);
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.check_login_attempts(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.record_login_attempt(text, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.check_login_attempts(text) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.record_login_attempt(text, boolean) TO anon, authenticated;
NOTIFY pgrst, 'reload schema';
COMMIT;
