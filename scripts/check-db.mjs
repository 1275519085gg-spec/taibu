// Run from the project root with node --env-file=.env scripts/check-db.mjs
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SECRET_KEY
);

async function main() {
  const { data: gateways, error: gError } = await supabase.from('ai_gateways').select('*');
  console.log('Gateways:', gateways, gError);

  const { data: models, error: mError } = await supabase.from('ai_models').select('*').eq('is_enabled', true);
  console.log('Models:', models, mError);
}
main();
