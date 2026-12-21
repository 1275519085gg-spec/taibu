-- 删除 gemma-4-31b 绑定中不存在于 OpenRouter 的三个 fallback 条目
-- 这三个 model_id_override 在 OpenRouter 免费目录中没有对应模型，
-- 导致 runWithSourceFallback 尝试全部 5 个 source 后以 404 结束。
-- 保留 priority=1（google/gemma-4-26b-a4b-it:free）
-- 和 priority=2（google/gemma-4-31b-it:free），二者均已确认存在。

DELETE FROM public.ai_model_gateway_bindings
WHERE model_id IN (
  SELECT id FROM public.ai_models WHERE model_key = 'gemma-4-31b'
)
AND model_id_override IN (
  'meta-llama/llama-4-scout:free',
  'meta-llama/llama-4-maverick:free',
  'qwen/qwen2.5-vl-72b-instruct:free'
);
