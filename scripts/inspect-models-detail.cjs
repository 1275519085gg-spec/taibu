const { Client } = require('pg');
(async () => {
  const dbUrl = process.env.SUPABASE_DB_URL;
  const client = new Client({ connectionString: dbUrl, statement_timeout: 0 });
  await client.connect();
  const r = await client.query(`
    SELECT model_key, display_name, vendor, usage_type,
           supports_reasoning, is_reasoning_default, supports_vision,
           routing_mode, default_temperature, default_max_tokens,
           default_reasoning_effort, reasoning_effort_format,
           custom_parameters, sort_order, is_enabled,
           required_tier, reasoning_required_tier
    FROM public.ai_models
    ORDER BY sort_order NULLS LAST, model_key
  `);
  for (const row of r.rows) console.log(JSON.stringify(row, null, 2));
  await client.end();
})().catch((e) => { console.error('❌', e?.message || e); process.exit(1); });
