-- 为 gemma-4-31b 添加第二个绑定：gemma-4-31b-it:free 作为备用（priority=2）
-- 原有 priority=1 绑定为 google/gemma-4-26b-a4b-it:free
-- 当主模型限速时，source-runtime 自动切换到次级绑定

INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'google/gemma-4-31b-it:free', true, 2
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'openrouter'
ON CONFLICT DO NOTHING;
