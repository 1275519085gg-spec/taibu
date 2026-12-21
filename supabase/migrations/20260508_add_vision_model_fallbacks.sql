-- 为 gemma-4-31b 添加三个额外 OpenRouter 免费视觉模型绑定（priority 3-5）
-- 当前回退链：gemma-4-26b-a4b-it:free(1) → gemma-4-31b-it:free(2)
--             → llama-4-scout:free(3) → llama-4-maverick:free(4) → qwen2.5-vl-72b:free(5)

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'meta-llama/llama-4-scout:free', true, 3
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'meta-llama/llama-4-maverick:free', true, 4
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'qwen/qwen2.5-vl-72b-instruct:free', true, 5
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;
