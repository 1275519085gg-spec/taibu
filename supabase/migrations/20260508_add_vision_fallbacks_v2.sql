-- 为 gemma-4-31b 添加三个额外 OpenRouter 免费视觉模型 fallback（priority 3-5）
-- 当前 priority=1/2（gemma 系列）限速时自动切换
-- 经 OpenRouter /api/v1/models 接口确认，以下三个模型真实存在且支持图片输入

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'nvidia/nemotron-3-nano-omni-30b-a3b-reasoning:free', true, 3
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'tencent/hy3-preview:free', true, 4
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'poolside/laguna-m.1:free', true, 5
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;
