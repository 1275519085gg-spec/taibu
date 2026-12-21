-- ============================================================
-- 20260819_drop_ai_gateways_check_constraints.sql
--
-- 背景：
--   ai_gateways.gateway_key 原本被 CHECK 约束白名单限定为
--     ARRAY['newapi','openrouter','gemini']
--   这会直接阻断用户接入新供应商（如 token.minapp.xin / 自建网关
--   / 第三方代理等），且 init_schema.sql 也没有提供扩展机制。
--   transport 同时被锁死为 'openai_compatible'，但 source-runtime
--   实际支持的 transport 字段语义其实更宽（OpenAI/Anthropic/Responses）。
--
-- 修复：
--   1. 移除 ai_gateways_gateway_key_check：允许任意 gateway_key
--   2. 移除 ai_gateways_transport_check：transport 由代码层负责校验
--      （source-runtime.ts 的 ManagedAISourceKey 校验已经覆盖）
-- ============================================================

set search_path = public, pg_temp;

alter table public.ai_gateways
    drop constraint if exists ai_gateways_gateway_key_check;

alter table public.ai_gateways
    drop constraint if exists ai_gateways_transport_check;

notify pgrst, 'reload schema';
