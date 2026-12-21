// Run from the project root with node --env-file=.env scripts/enable-vision.mjs
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SECRET_KEY
);

async function main() {
  // MiniMax-M3 supports vision (abab6.5/7 series)
  const { data, error } = await supabase
    .from('ai_models')
    .update({ 
        supports_vision: true,
        usage_type: 'vision' // Also set usage_type to vision to be sure
    })
    .eq('model_key', 'MiniMax-M3');
    
  console.log('Update result:', data, error);
}
main();
