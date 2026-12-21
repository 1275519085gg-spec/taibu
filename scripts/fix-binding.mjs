// Run from the project root with node --env-file=.env scripts/fix-binding.mjs
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SECRET_KEY
);

async function main() {
  // Update binding for MiniMax-M3 to use abab6.5s-chat which is a known vision model
  const { data, error } = await supabase
    .from('ai_model_gateway_bindings')
    .update({ 
        model_id_override: 'abab6.5s-chat'
    })
    .eq('model_id', '3e098f75-38a1-46ab-b7f0-9837475de377');
    
  console.log('Update result:', data, error);
}
main();
