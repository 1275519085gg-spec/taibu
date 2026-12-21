-- 添加 Gemini 视觉网关，用于手相/面相分析
-- 使用 Google Gemini OpenAI-compatible endpoint

-- 1. 扩展 ai_gateways.gateway_key 约束，支持 gemini
ALTER TABLE public.ai_gateways DROP CONSTRAINT IF EXISTS ai_gateways_gateway_key_check;
ALTER TABLE public.ai_gateways ADD CONSTRAINT ai_gateways_gateway_key_check
  CHECK (gateway_key = ANY (ARRAY['newapi'::text, 'octopus'::text, 'gemini'::text]));

-- 2. 添加 Gemini 网关（GEMINI_API_KEY 环境变量）
INSERT INTO public.ai_gateways (gateway_key, display_name, base_url, api_key_env_var, transport, is_enabled, notes)
VALUES (
  'gemini',
  'Google Gemini',
  'https://generativelanguage.googleapis.com/v1beta/openai',
  'GEMINI_API_KEY',
  'openai_compatible',
  true,
  'Google Gemini via OpenAI-compatible endpoint，用于视觉分析'
)
ON CONFLICT (gateway_key) DO UPDATE SET
  base_url = EXCLUDED.base_url,
  api_key_env_var = EXCLUDED.api_key_env_var,
  is_enabled = EXCLUDED.is_enabled,
  updated_at = now();

-- 3. 添加 Gemini 2.0 Flash 视觉模型
INSERT INTO public.ai_models (
  model_key, display_name, vendor, usage_type, supports_vision,
  supports_reasoning, is_reasoning_default, is_enabled, sort_order,
  required_tier, reasoning_required_tier, description
)
VALUES (
  'gemini-2.0-flash',
  'Gemini 2.0 Flash',
  'gemini',
  'vision',
  true,
  false,
  false,
  true,
  10,
  'free',
  'free',
  'Google Gemini 2.0 Flash - 多模态视觉分析'
)
ON CONFLICT (model_key) DO UPDATE SET
  display_name = EXCLUDED.display_name,
  supports_vision = EXCLUDED.supports_vision,
  usage_type = EXCLUDED.usage_type,
  is_enabled = EXCLUDED.is_enabled,
  updated_at = now();

-- 4. 创建模型与网关绑定
INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'gemini-2.0-flash', true, 1
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemini-2.0-flash' AND g.gateway_key = 'gemini'
ON CONFLICT DO NOTHING;

-- 5. 修正 MiniMax-M2.7：不是视觉模型，改为普通 chat 模型
UPDATE public.ai_models
SET supports_vision = false, usage_type = 'chat', updated_at = now()
WHERE model_key = 'MiniMax-M2.7';
