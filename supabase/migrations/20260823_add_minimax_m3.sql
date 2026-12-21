-- Migration: 添加 MiniMax-M3 模型，绑定到 newapi 网关
-- 同时把 newapi 网关 base_url 切到当前由量付费账户对应的 endpoint。
-- 所有语句均用 ON CONFLICT 进行幂等处理。

BEGIN;

-- 1. 更新 newapi 网关：base_url 指向 https://api.minimaxi.com/v1
INSERT INTO public.ai_gateways (gateway_key, display_name, base_url, api_key_env_var, transport, is_enabled, notes)
VALUES (
  'newapi',
  'NewAPI',
  'https://api.minimaxi.com/v1',
  'NEWAPI_API_KEY',
  'openai_compatible',
  true,
  'MiniMax MiniMax via OpenAI-compatible endpoint，按量充值'
)
ON CONFLICT (gateway_key) DO UPDATE SET
  base_url = EXCLUDED.base_url,
  is_enabled = EXCLUDED.is_enabled,
  notes = EXCLUDED.notes,
  updated_at = now();

-- 2. 添加 MiniMax-M3 模型（M3 是推理模型；保留 chat 用途）
INSERT INTO public.ai_models (
  model_key, display_name, vendor, usage_type,
  supports_vision, supports_reasoning, is_reasoning_default,
  is_enabled, sort_order, required_tier, reasoning_required_tier,
  description
)
VALUES (
  'MiniMax-M3',
  'MiniMax M3',
  'minimax',
  'chat',
  false,
  true,
  false,
  true,
  0,
  'free',
  'plus',
  'MiniMax 最新一代推理模型，按量充值账户'
)
ON CONFLICT (model_key) DO UPDATE SET
  display_name = EXCLUDED.display_name,
  supports_reasoning = EXCLUDED.supports_reasoning,
  is_reasoning_default = EXCLUDED.is_reasoning_default,
  is_enabled = EXCLUDED.is_enabled,
  sort_order = EXCLUDED.sort_order,
  description = EXCLUDED.description,
  updated_at = now();

-- 3. 绑定 M3 到 newapi 网关；model_id_override 让上游收到的就是 MiniMax-M3
INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, reasoning_model_id, is_enabled, priority)
SELECT m.id, g.id, 'MiniMax-M3', 'MiniMax-M3', true, 1
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'MiniMax-M3' AND g.gateway_key = 'newapi'
ON CONFLICT DO NOTHING;

COMMIT;
