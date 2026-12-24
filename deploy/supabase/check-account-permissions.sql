\set ON_ERROR_STOP on
BEGIN;
INSERT INTO auth.users (id, email, raw_user_meta_data) VALUES
  ('00000000-0000-4000-8000-00000000bee1', 'permission-a@example.invalid', '{"nickname":"A"}'),
  ('00000000-0000-4000-8000-00000000bee2', 'permission-b@example.invalid', '{"nickname":"B"}');
INSERT INTO public.bazi_charts (id, user_id, name, birth_date, birth_time) VALUES
  ('00000000-0000-4000-8000-00000000bee3', '00000000-0000-4000-8000-00000000bee1', 'private', '2000-01-01', '12:00');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-00000000bee2","role":"authenticated"}', true);
DO $$
BEGIN
  IF (SELECT count(*) FROM public.users) <> 1 THEN RAISE EXCEPTION 'profile isolation failed'; END IF;
  IF EXISTS (SELECT 1 FROM public.bazi_charts) THEN RAISE EXCEPTION 'chart read isolation failed'; END IF;
  UPDATE public.bazi_charts SET name = 'stolen';
  IF FOUND THEN RAISE EXCEPTION 'chart update isolation failed'; END IF;
  BEGIN
    INSERT INTO public.bazi_charts (user_id, name, birth_date) VALUES ('00000000-0000-4000-8000-00000000bee1', 'forged', '2000-01-01');
    RAISE EXCEPTION 'chart insert isolation failed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.users SET is_admin = true;
    RAISE EXCEPTION 'admin escalation allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  BEGIN
    UPDATE public.users SET ai_chat_count = 9999;
    RAISE EXCEPTION 'credit escalation allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  UPDATE public.users SET nickname = 'changed' WHERE id = auth.uid();
  IF NOT FOUND THEN RAISE EXCEPTION 'own profile update failed'; END IF;
  INSERT INTO public.bazi_charts (user_id, name, birth_date, birth_time)
  VALUES (auth.uid(), 'own', '2000-01-01', '12:00');
END $$;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
DO $$
BEGIN
  BEGIN
    PERFORM * FROM public.users;
    RAISE EXCEPTION 'anonymous profile read allowed';
  EXCEPTION WHEN insufficient_privilege THEN NULL;
  END;
  PERFORM * FROM public.app_settings;
  PERFORM public.record_login_attempt(' Guard@Test.Invalid ', false);
  IF (SELECT failed_count FROM public.check_login_attempts('guard@test.invalid')) <> 1 THEN
    RAISE EXCEPTION 'failed attempt was not recorded';
  END IF;
  PERFORM public.record_login_attempt('guard@test.invalid', true);
  IF (SELECT failed_count FROM public.check_login_attempts('guard@test.invalid')) <> 1 THEN
    RAISE EXCEPTION 'anonymous asserted success cleared failures';
  END IF;
END $$;
RESET ROLE;
SELECT set_config('taibu.test_admin_id', (SELECT id::text FROM public.users WHERE is_admin LIMIT 1), true);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', jsonb_build_object('sub', current_setting('taibu.test_admin_id'), 'role', 'authenticated')::text, true);
DO $$
DECLARE n integer; result jsonb;
BEGIN
  FOR n IN 1..10 LOOP
    result := public.consume_signup_slot_as_admin('permission-test-ip');
    IF result->>'allowed' <> 'true' THEN RAISE EXCEPTION 'signup limit blocked request %', n; END IF;
  END LOOP;
  result := public.consume_signup_slot_as_admin('permission-test-ip');
  IF result->>'allowed' <> 'false' THEN RAISE EXCEPTION 'signup limit allowed request 11'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
\echo 'Account permissions: profile/chart isolation, owner writes, escalation denial and anonymous access passed.'
