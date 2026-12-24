-- Fresh self-hosted installation: reuse the existing schema, add no business tables.
-- init_schema.sql enables RLS on only a subset of tables and lacks owner policies.
-- Existing data is preserved; all private tables become deny-by-default.
BEGIN;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO anon, authenticated, service_role;
GRANT ALL ON ALL TABLES IN SCHEMA public TO service_role;
GRANT ALL ON ALL SEQUENCES IN SCHEMA public TO service_role;

DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'public' LOOP
    EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('GRANT ALL ON public.%I TO authenticated', t);
    EXECUTE format('DROP POLICY IF EXISTS selfhost_admin ON public.%I', t);
    EXECUTE format('CREATE POLICY selfhost_admin ON public.%I TO authenticated USING (public.is_admin_user()) WITH CHECK (public.is_admin_user())', t);
  END LOOP;
  FOREACH t IN ARRAY ARRAY[
    'user_settings', 'bazi_charts', 'ziwei_charts', 'conversations',
    'bazi_case_profiles', 'bazi_case_events', 'annual_reports',
    'daliuren_divinations', 'face_readings', 'hepan_charts',
    'knowledge_bases', 'archived_sources',
    'liuyao_divinations', 'mbti_readings', 'ming_notes', 'ming_records',
    'palm_readings', 'qimen_charts', 'reminder_subscriptions', 'tarot_readings'
  ] LOOP
    EXECUTE format('DROP POLICY IF EXISTS selfhost_owner ON public.%I', t);
    EXECUTE format('CREATE POLICY selfhost_owner ON public.%I TO authenticated USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid())', t);
    EXECUTE format('CREATE INDEX IF NOT EXISTS %I ON public.%I (user_id)', 'selfhost_' || t || '_owner_idx', t);
  END LOOP;
END $$;

-- Never grant a normal user the ability to edit their tier, credits or admin bit.
REVOKE INSERT, UPDATE, DELETE ON public.users FROM authenticated;
GRANT INSERT (id, nickname, avatar_url, membership, ai_chat_count) ON public.users TO authenticated;
GRANT UPDATE (nickname, avatar_url, updated_at) ON public.users TO authenticated;
DROP POLICY IF EXISTS selfhost_user_insert ON public.users;
CREATE POLICY selfhost_user_insert ON public.users FOR INSERT TO authenticated
  WITH CHECK (id = auth.uid() AND NOT is_admin AND membership = 'free' AND ai_chat_count = 1 AND membership_expires_at IS NULL);

DROP POLICY IF EXISTS selfhost_message_owner ON public.conversation_messages;
CREATE POLICY selfhost_message_owner ON public.conversation_messages TO authenticated
  USING (EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = conversation_id AND c.user_id = auth.uid()))
  WITH CHECK (EXISTS (SELECT 1 FROM public.conversations c WHERE c.id = conversation_id AND c.user_id = auth.uid()));

DROP POLICY IF EXISTS selfhost_entry_owner ON public.knowledge_entries;
CREATE POLICY selfhost_entry_owner ON public.knowledge_entries TO authenticated
  USING (EXISTS (SELECT 1 FROM public.knowledge_bases k WHERE k.id = kb_id AND k.user_id = auth.uid()))
  WITH CHECK (EXISTS (SELECT 1 FROM public.knowledge_bases k WHERE k.id = kb_id AND k.user_id = auth.uid()));
CREATE INDEX IF NOT EXISTS selfhost_knowledge_entries_kb_idx ON public.knowledge_entries (kb_id);

-- Ledgers and server-owned notifications are readable, but cannot be minted by users.
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['credit_transactions', 'daily_checkins', 'notifications', 'scheduled_reminders'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS selfhost_owner_read ON public.%I', t);
    EXECUTE format('CREATE POLICY selfhost_owner_read ON public.%I FOR SELECT TO authenticated USING (user_id = auth.uid())', t);
  END LOOP;
END $$;

GRANT SELECT ON public.app_settings, public.announcements, public.ai_models,
  public.ai_gateways, public.ai_model_gateway_bindings TO anon;
DO $$
DECLARE t text;
BEGIN
  FOREACH t IN ARRAY ARRAY['app_settings', 'ai_models', 'ai_gateways', 'ai_model_gateway_bindings'] LOOP
    EXECUTE format('DROP POLICY IF EXISTS selfhost_config_read ON public.%I', t);
    EXECUTE format('CREATE POLICY selfhost_config_read ON public.%I FOR SELECT TO anon, authenticated USING (true)', t);
  END LOOP;
END $$;

CREATE OR REPLACE FUNCTION public.selfhost_create_user_profile()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = '' AS $$
BEGIN
  INSERT INTO public.users (id, nickname)
  VALUES (NEW.id, COALESCE(NULLIF(NEW.raw_user_meta_data->>'nickname', ''), '命理爱好者'))
  ON CONFLICT (id) DO NOTHING;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.selfhost_create_user_profile() FROM PUBLIC, anon, authenticated;
DROP TRIGGER IF EXISTS selfhost_create_user_profile ON auth.users;
CREATE TRIGGER selfhost_create_user_profile AFTER INSERT ON auth.users
  FOR EACH ROW EXECUTE FUNCTION public.selfhost_create_user_profile();
-- Backfill only missing profiles, keeping existing privileges and credits intact.
INSERT INTO public.users (id, nickname)
SELECT id, COALESCE(NULLIF(raw_user_meta_data->>'nickname', ''), '命理爱好者') FROM auth.users
ON CONFLICT (id) DO NOTHING;

NOTIFY pgrst, 'reload schema';
COMMIT;
