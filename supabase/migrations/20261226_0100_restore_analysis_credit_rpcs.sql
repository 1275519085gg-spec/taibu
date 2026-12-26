BEGIN;

CREATE OR REPLACE FUNCTION public.decrement_ai_chat_count(user_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  remaining integer;
BEGIN
  IF NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'Administrator privileges required' USING ERRCODE = '42501';
  END IF;

  UPDATE public.users AS u
  SET ai_chat_count = u.ai_chat_count - 1,
      updated_at = now()
  WHERE u.id = $1 AND u.ai_chat_count > 0
  RETURNING u.ai_chat_count INTO remaining;
  RETURN remaining;
END;
$$;

CREATE OR REPLACE FUNCTION public.increment_ai_chat_count(user_id uuid, amount integer)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  remaining integer;
BEGIN
  IF NOT public.is_admin_user() THEN
    RAISE EXCEPTION 'Administrator privileges required' USING ERRCODE = '42501';
  END IF;
  IF $2 IS NULL OR $2 <= 0 THEN
    RAISE EXCEPTION 'Credit amount must be positive' USING ERRCODE = '22023';
  END IF;

  UPDATE public.users AS u
  SET ai_chat_count = COALESCE(u.ai_chat_count, 0) + $2,
      updated_at = now()
  WHERE u.id = $1
  RETURNING u.ai_chat_count INTO remaining;
  RETURN remaining;
END;
$$;

REVOKE ALL ON FUNCTION public.decrement_ai_chat_count(uuid) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.increment_ai_chat_count(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.decrement_ai_chat_count(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.increment_ai_chat_count(uuid, integer) TO authenticated;

NOTIFY pgrst, 'reload schema';
COMMIT;
