-- 为 bazi_charts 表添加 AI 分析结果专用字段
-- 解决：每次查看已保存命盘都需要重新分析的问题

ALTER TABLE public.bazi_charts
ADD COLUMN IF NOT EXISTS wuxing_analysis text,
ADD COLUMN IF NOT EXISTS wuxing_reasoning text,
ADD COLUMN IF NOT EXISTS wuxing_model_id text,
ADD COLUMN IF NOT EXISTS wuxing_analyzed_at timestamp with time zone,
ADD COLUMN IF NOT EXISTS personality_analysis text,
ADD COLUMN IF NOT EXISTS personality_reasoning text,
ADD COLUMN IF NOT EXISTS personality_model_id text,
ADD COLUMN IF NOT EXISTS personality_analyzed_at timestamp with time zone;

-- 添加注释
COMMENT ON COLUMN public.bazi_charts.wuxing_analysis IS '五行分析内容';
COMMENT ON COLUMN public.bazi_charts.wuxing_reasoning IS '五行分析推理过程';
COMMENT ON COLUMN public.bazi_charts.wuxing_model_id IS '五行分析使用的模型ID';
COMMENT ON COLUMN public.bazi_charts.wuxing_analyzed_at IS '五行分析时间';
COMMENT ON COLUMN public.bazi_charts.personality_analysis IS '人格分析内容';
COMMENT ON COLUMN public.bazi_charts.personality_reasoning IS '人格分析推理过程';
COMMENT ON COLUMN public.bazi_charts.personality_model_id IS '人格分析使用的模型ID';
COMMENT ON COLUMN public.bazi_charts.personality_analyzed_at IS '人格分析时间';

-- 添加索引提高查询效率
CREATE INDEX IF NOT EXISTS idx_bazi_charts_wuxing_analyzed_at ON public.bazi_charts(wuxing_analyzed_at) WHERE wuxing_analyzed_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_bazi_charts_personality_analyzed_at ON public.bazi_charts(personality_analyzed_at) WHERE personality_analyzed_at IS NOT NULL;
