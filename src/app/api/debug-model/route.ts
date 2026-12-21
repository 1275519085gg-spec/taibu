import { jsonOk } from '@/lib/api-utils';
import { getSystemAdminClient } from '@/lib/supabase-server';

export async function GET() {
    const supabase = getSystemAdminClient();

    const { data: models } = await supabase.from('ai_models').select('*');
    const { data: bindings } = await supabase.from('ai_model_gateway_bindings').select('*');
    const { data: gateways } = await supabase.from('ai_gateways').select('*');

    return jsonOk({ 
        models,
        bindings,
        gateways
    });
}
