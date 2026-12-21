import type { NextRequest } from 'next/server';
import { jsonError, jsonOk, requireAdminUser } from '@/lib/api-utils';
import { getSystemAdminClient } from '@/lib/supabase-server';

export async function GET(request: NextRequest) {
    const auth = await requireAdminUser(request);
    if ('error' in auth) {
        return jsonError(auth.error.message, auth.error.status);
    }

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
