BEGIN;

ALTER TABLE public.ai_gateways DROP CONSTRAINT IF EXISTS ai_gateways_transport_check;
ALTER TABLE public.ai_gateways
  ADD CONSTRAINT ai_gateways_transport_check
  CHECK (transport = ANY (ARRAY['openai_compatible'::text, 'openai_responses'::text]));

DO $$
DECLARE
  target_gateway uuid;
  target_model uuid;
BEGIN
  SELECT id INTO target_gateway FROM public.ai_gateways WHERE gateway_key = 'octopus';
  IF target_gateway IS NULL THEN
    INSERT INTO public.ai_gateways
      (gateway_key, display_name, base_url, api_key_env_var, transport, is_enabled, notes)
    VALUES
      ('octopus', 'Codex Responses', 'https://api.kkai.win/v1', 'CODEX_API_KEY', 'openai_responses', true,
       'Server Codex Responses-compatible gateway')
    RETURNING id INTO target_gateway;
  ELSIF NOT EXISTS (
    SELECT 1 FROM public.ai_gateways
    WHERE id = target_gateway
      AND base_url = 'https://api.kkai.win/v1'
      AND api_key_env_var = 'CODEX_API_KEY'
      AND transport = 'openai_responses'
  ) THEN
    RAISE EXCEPTION 'Existing Octopus gateway has another configuration. Inspect it before adding Codex.';
  END IF;

  SELECT id INTO target_model FROM public.ai_models WHERE model_key = 'gpt-6.2-sol';
  IF target_model IS NULL THEN
    INSERT INTO public.ai_models
      (model_key, display_name, vendor, is_enabled, sort_order, required_tier,
       supports_reasoning, supports_vision, default_temperature, default_max_tokens,
       usage_type, routing_mode, description)
    VALUES
      ('gpt-6.2-sol', 'GPT 6.2 Sol', 'openai', true, 10, 'free',
       true, false, 0.7, 4096, 'chat', 'octopus',
       'Server Codex Responses gateway')
    RETURNING id INTO target_model;
  ELSIF NOT EXISTS (
    SELECT 1 FROM public.ai_models WHERE id = target_model AND routing_mode = 'octopus'
  ) THEN
    RAISE EXCEPTION 'Existing gpt-6.2-sol model uses another route. Inspect it before adding Codex.';
  END IF;

  INSERT INTO public.ai_model_gateway_bindings
    (model_id, gateway_id, model_id_override, is_enabled, priority)
  SELECT target_model, target_gateway, 'gpt-6.2-sol', true, 1
  WHERE NOT EXISTS (
    SELECT 1 FROM public.ai_model_gateway_bindings AS binding
    WHERE binding.model_id = target_model AND binding.gateway_id = target_gateway
  );
END $$;

NOTIFY pgrst, 'reload schema';
COMMIT;
