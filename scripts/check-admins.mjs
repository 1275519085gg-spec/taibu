// Run from the project root with node --env-file=.env scripts/check-admins.mjs <user-id>
import { createClient } from '@supabase/supabase-js';

const supabase = createClient(
  process.env.SUPABASE_URL,
  process.env.SUPABASE_SECRET_KEY
);

async function main() {
  const { data: user, error } = await supabase
    .from('users')
    .select('*')
    .eq('id', process.argv[2])
    .single();
    
  console.log('Public User info:', user, error);
}
main();
