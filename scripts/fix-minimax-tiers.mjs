// Run from the project root with node --env-file=.env scripts/fix-minimax-tiers.mjs
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SECRET_KEY
);

async function main() {
  const { data, error } = await supabase
    .from('ai_models')
    .update({ 
        required_tier: 'free',
        reasoning_required_tier: 'free'
    })
    .eq('vendor', 'minimax');
    
  console.log('Update result:', data, error);
}
main();
