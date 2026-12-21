/**
 * 单个 AI 模型网关绑定管理 API
 *
 * PATCH: 更新绑定设置
 * DELETE: 删除绑定
 * POST: 提升该绑定为首选来源
 */
import { NextRequest } from 'next/server';
import { requireAdminUser, jsonError, jsonOk, getSystemAdminClient } from '@/lib/api-utils';
import { clearModelCache } from '@/lib/server/ai-config';
import { isManagedSourceKey } from '@/lib/ai/source-runtime';

type RouteContext = {
    params: Promise<{ id: string; sourceId: string }>;
};

type BindingIdentityRow = {
    id: string;
    is_enabled: boolean;
    gateway?: { gateway_key: string | null; is_enabled?: boolean | null } | Array<{ gateway_key: string | null; is_enabled?: boolean | null }> | null;
};

function pickGateway(input: BindingIdentityRow['gateway']) {
    if (Array.isArray(input)) {
        return input[0] ?? null;
    }
    return input ?? null;
}

function normalizeOptionalTextField(
    value: unknown,
    fieldName: string,
): { value: string | null | undefined; error: string | null } {
    if (value === undefined) {
        return { value: undefined, error: null };
    }
    if (value === null) {
        return { value: null, error: null };
    }
    if (typeof value !== 'string') {
        return { value: undefined, error: `${fieldName} 必须是字符串或 null` };
    }

    return { value, error: null };
}

async function getBindingIdentity(
    supabase: ReturnType<typeof getSystemAdminClient>,
    modelId: string,
    sourceId: string,
): Promise<BindingIdentityRow | null> {
    const { data: binding } = await supabase
        .from('ai_model_gateway_bindings')
        .select(`
            id,
            is_enabled,
            gateway:ai_gateways (
                gateway_key,
                is_enabled
            )
        `)
        .eq('id', sourceId)
        .eq('model_id', modelId)
        .single();

    return (binding as BindingIdentityRow | null) || null;
}

export async function PATCH(request: NextRequest, context: RouteContext) {
    const authResult = await requireAdminUser(request);
    if ('error' in authResult) {
        return jsonError(authResult.error.message, authResult.error.status);
    }

    const { id: modelId, sourceId } = await context.params;
    const supabase = getSystemAdminClient();

    try {
        const body = await request.json();
        const updateData: Record<string, unknown> = {};
        if (body.modelIdOverride !== undefined) {
            const normalizedModelIdOverride = normalizeOptionalTextField(body.modelIdOverride, 'modelIdOverride');
            if (normalizedModelIdOverride.error) {
                return jsonError(normalizedModelIdOverride.error, 400);
            }
            updateData.model_id_override = normalizedModelIdOverride.value;
        }
        if (body.reasoningModelId !== undefined) {
            const normalizedReasoningModelId = normalizeOptionalTextField(body.reasoningModelId, 'reasoningModelId');
            if (normalizedReasoningModelId.error) {
                return jsonError(normalizedReasoningModelId.error, 400);
            }
            updateData.reasoning_model_id = normalizedReasoningModelId.value;
        }
        if (body.isEnabled !== undefined) {
            if (typeof body.isEnabled !== 'boolean') {
                return jsonError('isEnabled 必须是布尔值', 400);
            }
            updateData.is_enabled = body.isEnabled;
        }
        if (body.priority !== undefined) {
            if (!Number.isInteger(body.priority) || body.priority < 0) {
                return jsonError('priority 必须是大于等于 0 的整数', 400);
            }
            updateData.priority = body.priority;
        }
        if (body.notes !== undefined) {
            const normalizedNotes = normalizeOptionalTextField(body.notes, 'notes');
            if (normalizedNotes.error) {
                return jsonError(normalizedNotes.error, 400);
            }
            updateData.notes = normalizedNotes.value;
        }

        if (body.isActive !== undefined && body.isActive !== true) {
            return jsonError('isActive 仅支持 true', 400);
        }

        const updateBinding = async () => {
            if (body.isActive === true) {
                // 如果要激活，先将其他绑定的优先级调低
                const { error: resetError } = await supabase.rpc('admin_demote_other_model_bindings', {
                    p_model_id: modelId,
                    p_source_id: sourceId
                });
                
                // 如果没有这个辅助 RPC，手动尝试（虽然可能有并发问题，但在单用户管理员环境下通常可行）
                if (resetError) {
                    const { data: others } = await supabase
                        .from('ai_model_gateway_bindings')
                        .select('id, priority')
                        .eq('model_id', modelId)
                        .neq('id', sourceId);
                    
                    if (others) {
                        for (const other of others) {
                            await supabase
                                .from('ai_model_gateway_bindings')
                                .update({ priority: (other.priority ?? 0) + 1 })
                                .eq('id', other.id);
                        }
                    }
                }
                
                updateData.priority = 0;
            }

            const { data: updated, error: upError } = await supabase
                .from('ai_model_gateway_bindings')
                .update({
                    ...updateData,
                    updated_at: new Date().toISOString(),
                })
                .eq('id', sourceId)
                .eq('model_id', modelId)
                .select()
                .maybeSingle();

            return { updated, upError };
        };

        const { updated, upError } = await updateBinding();

        if (upError) {
            console.error('[ai-models] Failed to update binding:', upError);
            return jsonError('更新来源失败', 500);
        }

        if (!updated) {
            return jsonError('来源不存在', 404);
        }

        clearModelCache();

        return jsonOk({ success: true });
    } catch (e) {
        console.error('[ai-models] Invalid request body:', e);
        return jsonError('请求格式错误', 400);
    }
}

export async function DELETE(request: NextRequest, context: RouteContext) {
    const authResult = await requireAdminUser(request);
    if ('error' in authResult) {
        return jsonError(authResult.error.message, authResult.error.status);
    }

    const { id: modelId, sourceId } = await context.params;
    const supabase = getSystemAdminClient();
    const binding = await getBindingIdentity(supabase, modelId, sourceId);

    if (!binding) {
        return jsonError('来源不存在', 404);
    }

    const gateway = pickGateway(binding.gateway);
    if (!gateway || !isManagedSourceKey(gateway.gateway_key)) {
        return jsonError('仅支持 NewAPI 和 Octopus 来源', 400);
    }

    const { error } = await supabase
        .from('ai_model_gateway_bindings')
        .delete()
        .eq('id', sourceId)
        .eq('model_id', modelId);

    if (error) {
        console.error('[ai-models] Failed to delete binding:', error);
        return jsonError('删除来源失败', 500);
    }

    clearModelCache();

    return jsonOk({ success: true });
}

export async function POST(request: NextRequest, context: RouteContext) {
    const authResult = await requireAdminUser(request);
    if ('error' in authResult) {
        return jsonError(authResult.error.message, authResult.error.status);
    }

    const { id: modelId, sourceId } = await context.params;
    const supabase = getSystemAdminClient();

    // 激活来源：调低其他来源优先级，将此来源设为 0
    const { data: others } = await supabase
        .from('ai_model_gateway_bindings')
        .select('id, priority')
        .eq('model_id', modelId)
        .neq('id', sourceId);
    
    if (others) {
        for (const other of others) {
            await supabase
                .from('ai_model_gateway_bindings')
                .update({ priority: (other.priority ?? 0) + 1 })
                .eq('id', other.id);
        }
    }

    const { data: updated, error } = await supabase
        .from('ai_model_gateway_bindings')
        .update({
            priority: 0,
            is_enabled: true,
            updated_at: new Date().toISOString(),
        })
        .eq('id', sourceId)
        .eq('model_id', modelId)
        .select()
        .maybeSingle();

    if (error) {
        console.error('[ai-models] Failed to activate binding:', error);
        return jsonError('激活来源失败', 500);
    }

    if (!updated) {
        return jsonError('来源不存在', 404);
    }

    clearModelCache();

    return jsonOk({ success: true, message: '来源已激活' });
}
