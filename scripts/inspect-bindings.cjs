const { Client } = require('pg');
(async () => {
  const dbUrl = process.env.SUPABASE_DB_URL;
  const client = new Client({ connectionString: dbUrl, statement_timeout: 0 });
  await client.connect();
  // Check if there are still bindings for the existing MiniMax models
  const r = await client.query(`
    SELECT
      m.model_key,
      m.routing_mode,
      m.is_enabled AS model_enabled,
      g.gateway_key,
      g.base_url,
      g.api_key_env_var,
      g.is_enabled AS gateway_enabled,
      b.is_enabled AS binding_enabled,
      b.priority,
      b.model_id_override,
      b.reasoning_model_id
    FROM public.ai_models m
    LEFT JOIN public.ai_model_gateway_bindings b ON b.model_id = m.id
    LEFT JOIN public.ai_gateways g ON g.id = b.gateway_id
    WHERE m.model_key IN ('MiniMax-M2.5','MiniMax-M2.1','gpt-5.4','MiniMax-M3')
    ORDER BY m.model_key, b.priority NULLS LAST
  `);
  for (const row of r.rows) {
    console.log(JSON.stringify(row, null, 2));
  }
  await client.end();
})().catch((e) => { console.error('❌', e?.message || e); process.exit(1); });
