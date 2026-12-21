// Run from the project root with node --env-file=.env scripts/enable-vision-v2.mjs
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SECRET_KEY
);

async function main() {
  const { data, error } = await supabase
    .from('ai_models')
    .update({ 
        supports_vision: true,
        usage_type: 'vision',
        required_tier: 'free',
        reasoning_required_tier: 'free', // Enable reasoning for free users for this model
        is_reasoning_default: false // Let user choose
    })
    .eq('model_key', 'MiniMax-M3');
    
  console.log('Update result:', data, error);
}
main();
