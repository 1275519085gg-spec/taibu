-- 添加 Google Gemini API 网关配置
-- 用于手相、面相等功能

-- 插入 Google Gemini API 网关（如果不存在）
INSERT INTO public.ai_gateways (gateway_key, display_name, base_url, api_key_env_var, transport, is_enabled, notes)
VALUES ('google', 'Google Gemini API', 'https://generativelanguage.googleapis.com/v1beta', 'GEMINI_API_KEY', 'openai_compatible', true, 'Gemini视觉模型网关')
ON CONFLICT (gateway_key) DO NOTHING;

-- 为 gemma-4-31b 模型绑定 Google 网关（如果绑定不存在）
INSERT INTO public.ai_model_gateway_bindings (model_id, gateway_id, model_id_override, is_enabled, priority)
SELECT 
    m.id as model_id,
    g.id as gateway_id,
    'gemini-2.0-flash' as model_id_override,  -- 使用实际调用的模型名
    true as is_enabled,
    10 as priority
FROM public.ai_models m
CROSS JOIN public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b' 
  AND g.gateway_key = 'google'
  AND NOT EXISTS (
    SELECT 1 FROM public.ai_model_gateway_bindings b 
    WHERE b.model_id = m.id AND b.gateway_id = g.id
  );
