// Run from the project root with node --env-file=.env test-db-fetch.cjs
async function run() {
  const supabase = require('@supabase/supabase-js').createClient(
    process.env.SUPABASE_URL,
    process.env.SUPABASE_SECRET_KEY
  );

  const MODEL_SELECT = `
    model_key,
    display_name,
    vendor,
    usage_type,
    routing_mode,
    bindings:ai_model_gateway_bindings (
      id,
      model_id_override,
      reasoning_model_id,
      is_enabled,
      priority,
      notes,
      gateway:ai_gateways (
        gateway_key,
        display_name,
        base_url,
        api_key_env_var,
        transport,
        is_enabled
      )
    )
  `;

  const { data } = await supabase
    .from('ai_models')
    .select(MODEL_SELECT)
    .eq('is_enabled', true)
    .order('sort_order', { ascending: true });
    
  console.log(JSON.stringify(data, null, 2));
}
run();
