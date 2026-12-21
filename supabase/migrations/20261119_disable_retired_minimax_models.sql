-- 下架 MiniMax 已停服模型，补上仍可用的 M3.1-Flash
--
-- 背景：
--   MiniMax 网关（api.minimaxi.com）已停服 M2 / M2.1 / M2.5 / M2.7 全系列，
--   实测请求均返回 404 "The model ... is no longer available. (2069)"。
--   ai_models 里 MiniMax-M2.7 / MiniMax-M2.7-highspeed 已停用，
--   但 MiniMax-M2.5 / MiniMax-M2.1 漏停用，用户选中后必然报错。
--   同网关下 MiniMax-M3 与 MiniMax-M3.1-Flash 仍可用（实测 200）。
--
-- 处理：
--   1) 停用 MiniMax-M2.5 / MiniMax-M2.1
--   2) 新增 MiniMax-M3.1-Flash 并绑定 newapi 网关
--
-- 回滚：
--   UPDATE public.ai_models SET is_enabled = true
--    WHERE model_key IN ('MiniMax-M2.5', 'MiniMax-M2.1');
--   DELETE FROM public.ai_models WHERE model_key = 'MiniMax-M3.1-Flash';
--   DELETE FROM public.ai_model_gateway_bindings b
--    USING public.ai_models m
--    WHERE b.model_id = m.id AND m.model_key = 'MiniMax-M3.1-Flash';

-- 1) 停用已停服的 MiniMax 模型
UPDATE public.ai_models
SET is_enabled = false,
    updated_at = now()
WHERE model_key IN ('MiniMax-M2.5', 'MiniMax-M2.1');

-- 2) 新增仍可用的 MiniMax-M3.1-Flash
INSERT INTO public.ai_models
  (model_key, display_name, vendor, is_enabled, sort_order, required_tier,
   usage_type, routing_mode, supports_reasoning, is_reasoning_default,
   supports_vision, default_temperature, default_max_tokens, description)
VALUES
  ('MiniMax-M3.1-Flash', 'MiniMax M3.1 Flash', 'minimax', true, 5, 'free',
   'chat', 'newapi', false, false, false, 0.7, 4000,
   'MiniMax M3.1 快速版,经 NewAPI 网关提供')
ON CONFLICT (model_key) DO NOTHING;

-- 3) 绑定 newapi 网关
INSERT INTO public.ai_model_gateway_bindings
  (model_id, gateway_id, model_id_override, is_enabled, priority, notes)
SELECT m.id, g.id, 'MiniMax-M3.1-Flash', true, 1,
       'NewAPI(MiniMax) 网关;实测可用'
FROM public.ai_models m, public.ai_gateways g
WHERE m.model_key = 'MiniMax-M3.1-Flash'
  AND g.gateway_key = 'newapi'
  AND NOT EXISTS (
    SELECT 1 FROM public.ai_model_gateway_bindings b
    WHERE b.model_id = m.id
      AND b.gateway_id = g.id
      AND b.model_id_override = 'MiniMax-M3.1-Flash'
  );
