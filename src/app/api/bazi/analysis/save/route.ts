/**
 * 保存八字 AI 分析结果
 *
 * 分析完成后，将结果直接保存到 bazi_charts 表，
 * 避免后续查看时需要重新从 conversations 表加载
 */

import { NextRequest } from 'next/server';
import { jsonError, jsonOk, requireUserContext, getSystemAdminClient } from '@/lib/api-utils';

export async function POST(request: NextRequest) {
    try {
        const auth = await requireUserContext(request);
        if ('error' in auth) {
            return jsonError(auth.error.message, auth.error.status);
        }

        const body = await request.json() as {
            chartId: string;
            type: 'wuxing' | 'personality';
            analysis: string;
            reasoning?: string | null;
            modelId?: string | null;
        };

        if (!body.chartId || typeof body.chartId !== 'string') {
            return jsonError('缺少命盘ID', 400);
        }

        if (!body.type || !['wuxing', 'personality'].includes(body.type)) {
            return jsonError('分析类型无效', 400);
        }

        if (!body.analysis || typeof body.analysis !== 'string') {
            return jsonError('缺少分析内容', 400);
        }

        // 验证命盘归属
        const { data: chart, error: chartError } = await auth.db
            .from('bazi_charts')
            .select('id, user_id')
            .eq('id', body.chartId)
            .eq('user_id', auth.user.id)
            .maybeSingle();

        if (chartError || !chart) {
            return jsonError('未找到命盘或无权限', 404);
        }

        // 构建更新字段
        const timestamp = new Date().toISOString();
        const updatePayload: Record<string, unknown> = {
            [`${body.type}_analysis`]: body.analysis,
            [`${body.type}_reasoning`]: body.reasoning ?? null,
            [`${body.type}_model_id`]: body.modelId ?? null,
            [`${body.type}_analyzed_at`]: timestamp,
        };

        // 使用 system admin client 绕过 RLS
        const serviceClient = getSystemAdminClient();
        const { error: updateError } = await serviceClient
            .from('bazi_charts')
            .update(updatePayload)
            .eq('id', body.chartId);

        if (updateError) {
            console.error('[bazi/analysis/save] failed to save analysis:', updateError);
            return jsonError('保存分析结果失败', 500);
        }

        return jsonOk({ success: true, timestamp });
    } catch (error) {
        console.error('[bazi/analysis/save] error:', error);
        return jsonError('服务器错误', 500);
    }
}