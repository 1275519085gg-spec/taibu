/**
 * 宝宝起名 API
 *
 * - 接收前端的姓氏、生辰、字数偏好等参数
 * - 调用现有 AI 调用能力（src/lib/ai/ai.ts）流式返回
 * - 与八字/紫微等接口一样走 SSE 协议
 *
 * 计费策略：
 * - 当前不强制鉴权（前端未做付费解锁时直接返回）
 * - 后续接入付费后，可在 requireUserContext 中校验用户配额
 */

import { NextRequest } from 'next/server';
import { jsonError } from '@/lib/api-utils';
import { callAIStream } from '@/lib/ai/ai';

export const dynamic = 'force-dynamic';
export const runtime = 'nodejs';

interface NamingRequestBody {
    prompt: string;
    surname: string;
    gender: 'male' | 'female';
    birthYear: number;
    birthMonth: number;
    birthDay: number;
    birthHour: number;
    charCount: 1 | 2;
    avoidChars?: string;
}

const CHAR_COUNT_LABEL: Record<1 | 2, string> = {
    1: '单字名（姓 + 1 个字）',
    2: '双字名（姓 + 2 个字）',
};

const GENDER_LABEL: Record<'male' | 'female', string> = {
    male: '男',
    female: '女',
};

export async function POST(request: NextRequest) {
    const body = (await request.json().catch(() => null)) as NamingRequestBody | null;
    if (!body || !body.surname || !body.gender) {
        return jsonError('缺少必要参数', 400);
    }

    // 鉴权（暂时可选，避免本地开发被卡；后续接入会员后改为 requireUserContext）
    // await requireUserContext(request);

    const userPrompt = buildUserPrompt(body);

    try {
        const stream = await callAIStream(
            [
                { role: 'system', content: body.prompt },
                { role: 'user', content: userPrompt },
            ],
            'general',
            '',           // chartContext
            undefined,    // modelId → 使用默认模型
            { temperature: 0.85 }
        );

        return new Response(stream, {
            headers: {
                'Content-Type': 'text/event-stream; charset=utf-8',
                'Cache-Control': 'no-cache, no-transform',
                'Connection': 'keep-alive',
            },
        });
    } catch (err) {
        const message = err instanceof Error ? err.message : 'AI 调用失败';
        return jsonError(message, 500);
    }
}

function buildUserPrompt(body: NamingRequestBody): string {
    const avoid = body.avoidChars?.trim()
        ? `\n- 避免使用的字：${body.avoidChars.trim()}（家族长辈用字、近亲名字同字）`
        : '';

    return `请为以下新生儿起名：

【基本信息】
- 姓氏：${body.surname}
- 性别：${GENDER_LABEL[body.gender]}
- 出生时间：${body.birthYear} 年 ${body.birthMonth} 月 ${body.birthDay} 日 ${body.birthHour} 时
- 名字字数：${CHAR_COUNT_LABEL[body.charCount]}${avoid}

【要求】
- 严格按照系统提示中规定的 JSON 格式输出
- 一次性返回恰好 20 个候选名字
- 名字之间风格应有差异化（古典、文雅、活泼、阳光等），不要 20 个雷同风格
- 名字寓意要好，避免消极、谐音梗、政治人物姓名等
- 不要任何开场白，直接输出 JSON`;
}