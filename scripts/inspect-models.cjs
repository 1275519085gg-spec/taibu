const fs = require('node:fs');
const path = require('node:path');
const { Client } = require('pg');

(async () => {
  const dbUrl = process.env.SUPABASE_DB_URL;
  if (!dbUrl) { console.error('❌ SUPABASE_DB_URL 未设置'); process.exit(2); }
  const client = new Client({ connectionString: dbUrl, statement_timeout: 0 });
  await client.connect();
  const r = await client.query(`
    SELECT
      m.model_key,
      m.display_name,
      m.vendor,
      m.usage_type,
      m.is_enabled AS model_enabled,
      g.gateway_key,
      g.base_url,
      g.is_enabled AS gateway_enabled,
      b.model_id_override,
      b.is_enabled AS binding_enabled,
      b.priority
    FROM public.ai_models m
    LEFT JOIN public.ai_model_gateway_bindings b ON b.model_id = m.id
    LEFT JOIN public.ai_gateways g ON g.id = b.gateway_id
    ORDER BY m.sort_order NULLS LAST, m.model_key
  `);
  console.log('rows:', r.rows.length);
  for (const row of r.rows) {
    console.log(JSON.stringify(row, null, 2));
  }
  await client.end();
})().catch((e) => { console.error('❌', e?.message || e); process.exit(1); });
