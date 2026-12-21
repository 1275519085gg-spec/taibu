-- ai_gateways 와 ai_model_gateway_bindings 는 AI 라우팅 설정 정보이며,
-- 서버 사이드에서 anon 권한으로도 읽어야 하므로 공개 읽기 정책을 추가합니다.

-- ai_gateways: 공개 읽기 허용
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'ai_gateways' AND policyname = 'ai_gateways_read_public'
    ) THEN
        CREATE POLICY ai_gateways_read_public ON public.ai_gateways
            FOR SELECT USING (true);
    END IF;
END$$;

-- ai_model_gateway_bindings: 공개 읽기 허용
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'ai_model_gateway_bindings' AND policyname = 'ai_model_gateway_bindings_read_public'
    ) THEN
        CREATE POLICY ai_model_gateway_bindings_read_public ON public.ai_model_gateway_bindings
            FOR SELECT USING (true);
    END IF;
END$$;

-- ai_models: 공개 읽기 허용 (이미 있을 수 있음)
DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_policies
        WHERE schemaname = 'public' AND tablename = 'ai_models' AND policyname = 'ai_models_read_public'
    ) THEN
        CREATE POLICY ai_models_read_public ON public.ai_models
            FOR SELECT USING (true);
    END IF;
END$$;
