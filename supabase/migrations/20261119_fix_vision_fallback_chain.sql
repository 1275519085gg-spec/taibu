-- 修复 gemma-4-31b 视觉链路
--
-- 背景：
--   1) gemini 网关：当前出口 IP 触发 Google 区域限制
--      400 "User location is not supported for the API use."
--   2) minapp 网关：override 'gpt-5.4' 在 token.minapp.xin 上不存在
--      503 model_not_found（分组 default 下无可用渠道）
--   结果：手相/面相等视觉分析全部失败。
--
-- 处理：
--   1) minapp 的 override 改为 'gpt-5.5'（实测 token.minapp.xin 上 gpt-5.5 支持图像输入）
--   2) 补一条 openrouter 绑定 'google/gemma-4-31b-it'（实测可识别图像），priority 5
--      → 优先级高于 gemini(10) 与 minapp(20)，作为视觉主源；后两者保留为兜底。
--
-- 回滚：反向执行下面两条语句即可。

-- 1) 修正 minapp 的模型覆盖
UPDATE public.ai_model_gateway_bindings b
SET model_id_override = 'gpt-5.5',
    notes = 'Gemini 免费层对出口 IP 有区域限制且配额严格(1-2 次/天);gpt-5.5 经 token.minapp.xin 兜底(实测支持图像输入)'
FROM public.ai_models m, public.ai_gateways g
WHERE b.model_id = m.id
  AND b.gateway_id = g.id
  AND m.model_key = 'gemma-4-31b'
  AND g.gateway_key = 'minapp';

-- 2) 补 OpenRouter 视觉绑定
INSERT INTO public.ai_model_gateway_bindings
  (model_id, gateway_id, model_id_override, is_enabled, priority, notes)
SELECT m.id, g.id, 'google/gemma-4-31b-it', true, 5,
       'OpenRouter 视觉主源,实测可识别图像;Gemini/minapp 作为兜底'
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'gemma-4-31b'
  AND g.gateway_key = 'openrouter'
  AND NOT EXISTS (
    SELECT 1 FROM public.ai_model_gateway_bindings b
    WHERE b.model_id = m.id
      AND b.gateway_id = g.id
      AND b.model_id_override = 'google/gemma-4-31b-it'
  );
