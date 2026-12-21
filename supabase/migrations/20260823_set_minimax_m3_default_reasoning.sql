-- Migration: 把 MiniMax-M3 标记为系统默认推理模型
-- 与 20260823_add_minimax_m3.sql 配合。前面那条声明模型行 + 绑定，
-- 这里把它设为 is_reasoning_default=true，并置顶 sort_order。

BEGIN;

UPDATE public.ai_models
SET is_reasoning_default = true,
    sort_order = 0,
    updated_at = now()
WHERE model_key = 'MiniMax-M3';

COMMIT;
