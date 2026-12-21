-- 添加 OpenRouter 视觉网关，替代不可用的 Gemini 直连
-- 使用 google/gemma-4-31b-it:free（支持图像输入，免费）

-- 1. 扩展 gateway_key 约束，支持 openrouter
ALTER TABLE public.ai_gateways DROP CONSTRAINT IF EXISTS ai_gateways_gateway_key_check;
ALTER TABLE public.ai_gateways ADD CONSTRAINT ai_gateways_gateway_key_check
  CHECK (gateway_key = ANY (ARRAY['newapi'::text, 'octopus'::text, 'gemini'::text, 'openrouter'::text]));

-- 2. 禁用旧的 Gemini 直连网关
UPDATE public.ai_gateways SET is_enabled = false WHERE gateway_key = 'gemini';

-- 3. 添加 OpenRouter 网关
INSERT INTO public.ai_gateways (gateway_key, display_name, base_url, api_key_env_var, transport, is_enabled, notes)
VALUES (
  'openrouter',
  'OpenRouter',
  'https://openrouter.ai/api/v1',
  'OPENROUTER_API_KEY',
  'openai_compatible',
  true,
  'OpenRouter 统一网关，支持多家免费视觉模型'
)
ON CONFLICT (gateway_key) DO UPDATE SET
  base_url = EXCLUDED.base_url,
  api_key_env_var = EXCLUDED.api_key_env_var,
  is_enabled = EXCLUDED.is_enabled,
  updated_at = now();

-- 4. 添加 Gemma 4 31B 视觉模型
INSERT INTO public.ai_models (
  model_key, display_name, vendor, usage_type, supports_vision,
  supports_reasoning, is_reasoning_default, is_enabled, sort_order,
  required_tier, reasoning_required_tier, description
)
VALUES (
  'gemma-4-31b',
  'Gemma 4 31B',
  'google',
  'vision',
  true,
  false,
  false,
  true,
  10,
  'free',
  'free',
  'Google Gemma 4 31B via OpenRouter - 多模态视觉分析（免费）'
)
ON CONFLICT (model_key) DO UPDATE SET
  display_name = EXCLUDED.display_name,
  supports_vision = EXCLUDED.supports_vision,
  usage_type = EXCLUDED.usage_type,
  is_enabled = EXCLUDED.is_enabled,
  updated_at = now();

-- 5. 绑定 gemma-4-31b 到 OpenRouter 网关
INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'google/gemma-4-31b-it:free', true, 1
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;

-- 6. 禁用旧的 gemini-2.0-flash 模型（已改用 gemma-4-31b）
UPDATE public.ai_models SET is_enabled = false WHERE model_key = 'gemini-2.0-flash';
