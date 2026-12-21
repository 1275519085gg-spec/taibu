-- 删除不支持图片输入的 OpenRouter 免费模型绑定
-- tencent/hy3-preview 和 poolside/laguna-m.1 在 OpenRouter 返回 "No endpoints found that support image input"

DELETE FROM public.ai_model_gateway_bindings
WHERE model_id IN (SELECT id FROM public.ai_models WHERE model_key = 'gemma-4-31b')
  AND model_id_override IN ('tencent/hy3-preview:free', 'poolside/laguna-m.1:free');
