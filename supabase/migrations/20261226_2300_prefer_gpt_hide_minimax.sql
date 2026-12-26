-- Keep MiniMax configuration for later channel restoration, hide it for now.
BEGIN;
UPDATE public.ai_models
SET is_enabled = false, updated_at = now()
WHERE vendor = 'minimax';

UPDATE public.ai_models
SET is_enabled = true, sort_order = 0, updated_at = now()
WHERE model_key = 'gpt-6.2-sol';

NOTIFY pgrst, 'reload schema';
COMMIT;
