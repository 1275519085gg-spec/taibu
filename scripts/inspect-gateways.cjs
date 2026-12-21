const { Client } = require('pg');
(async () => {
  const dbUrl = process.env.SUPABASE_DB_URL;
  const client = new Client({ connectionString: dbUrl, statement_timeout: 0 });
  await client.connect();
  const r = await client.query(`
    SELECT gateway_key, display_name, base_url, api_key_env_var, transport, is_enabled, notes
    FROM public.ai_gateways
    ORDER BY gateway_key
  `);
  console.log('Gateways:');
  for (const row of r.rows) console.log(JSON.stringify(row, null, 2));

  // Check what api keys are loaded (don't print values, just whether they are set)
  const envKeys = ['NEWAPI_API_KEY', 'MINAPP_API_KEY', 'OPENAI_API_KEY', 'GEMINI_API_KEY', 'OCTOPUS_API_KEY'];
  console.log('\nEnv var presence (true=set, false=missing):');
  for (const k of envKeys) console.log(`  ${k}: ${!!process.env[k] ? 'set' : 'missing'}`);

  await client.end();
})().catch((e) => { console.error('❌', e?.message || e); process.exit(1); });
