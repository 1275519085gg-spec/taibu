-- 查看实际的 gateway_key 值
SELECT gateway_key, COUNT(*) FROM public.ai_gateways GROUP BY gateway_key;
