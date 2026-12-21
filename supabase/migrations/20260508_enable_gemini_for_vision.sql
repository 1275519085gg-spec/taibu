-- 重新启用 Gemini 直连网关，作为视觉分析的主要来源
-- Gemini 2.0 Flash 免费且限速宽松，OpenRouter 免费模型限速严格仅作备用

-- 1. 重新启用 Gemini 网关
UPDATE public.ai_gateways
SET is_enabled = true, updated_at = now()
WHERE gateway_key = 'gemini';

-- 2. 为 gemma-4-31b 添加 Gemini 绑定（priority=0，最高优先级）
--    model_id_override 使用 gemini-2.0-flash，经过 Gemini OpenAI-compatible endpoint 调用
INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT m.id, g.id, 'gemini-2.0-flash', true, 0
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' AND g.gateway_key = 'gemini'
ON CONFLICT DO NOTHING;
