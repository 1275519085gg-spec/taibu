import { runDirectAnalysisFlow } from '@/lib/ai/direct-analysis-client';
import { getCustomProvider } from '@/lib/chat/custom-provider';
import type { DirectStreamingRequest } from '@/lib/hooks/useStreamingResponse';

function wrapBareChartBlocks(content: string): string {
  const lines = content.split('\n');
  const result: string[] = [];
  let i = 0;
  let inFence = false;

  while (i < lines.length) {
    const line = lines[i];
    const trimmedLine = line.trim();

    if (/^```/.test(trimmedLine)) {
      inFence = !inFence;
      result.push(line);
      i++;
      continue;
    }

    if (inFence) {
      result.push(line);
      i++;
      continue;
    }

    if (trimmedLine.startsWith('{')) {
      // Scan for matching closing brace, tracking strings to avoid false brace matches
      let depth = 0;
      let endLine = -1;
      let inStr = false;
      let escaped = false;

      outer: for (let j = i; j < lines.length; j++) {
        for (const ch of lines[j]) {
          if (escaped) { escaped = false; continue; }
          if (ch === '\\' && inStr) { escaped = true; continue; }
          if (ch === '"') { inStr = !inStr; continue; }
          if (inStr) continue;
          if (ch === '{') depth++;
          else if (ch === '}') {
            depth--;
            if (depth === 0) { endLine = j; break outer; }
          }
        }
      }

      if (endLine !== -1) {
        const jsonLines = lines.slice(i, endLine + 1);
        const jsonStr = jsonLines.join('\n');
        try {
          const parsed = JSON.parse(jsonStr) as Record<string, unknown>;
          if (parsed && typeof parsed === 'object' && 'chartType' in parsed) {
            result.push('');
            result.push('```json');
            result.push(...jsonLines);
            result.push('```');
            i = endLine + 1;
            continue;
          }
        } catch {
          // Not valid JSON — fall through and treat as normal text
        }
      }
    }

    result.push(line);
    i++;
  }

  return result.join('\n');
}

function cleanChartCodeFences(content: string): string {
  // 清理 ```chart 代码块内非 JSON 前缀（如 AI 在 JSON 前写的类型名或注释行）
  return content.replace(
    /(```chart[ \t]*\n)([\s\S]*?)(```)/g,
    (_match, open, body, close) => {
      const trimmed = body.trim();
      // Find the first `{` — everything before it is stray AI text
      const braceIdx = trimmed.indexOf('{');
      if (braceIdx > 0) {
        return `${open}${trimmed.slice(braceIdx)}\n${close}`;
      }
      return `${open}${trimmed}\n${close}`;
    },
  );
}

function sanitizeAnalysisContent(content: string): string {
  // 剥离 <think>...</think> 推理标签
  let result = content.replace(/<think>[\s\S]*?<\/think>/gi, '').trim();

  // 移除 AI 在 JSON 块或代码围栏前单独输出的 "chart" 标签行
  result = result.replace(/(?:^|\n)[ \t]*chart[ \t]*(?=\n[ \t]*(?:```|\{))/gi, '');

  // 将 "chart = {" / "chart={" 赋值语法转为纯 JSON 块（去掉 "chart =" 前缀）
  result = result.replace(/(?:^|\n)([ \t]*)chart\s*=\s*(\{)/g, '\n$1$2');

  // 清理 ```chart 块内非 JSON 前缀
  result = cleanChartCodeFences(result);

  // 将裸 JSON 图表块（含 chartType 字段）包裹为 ```json 代码块
  result = wrapBareChartBlocks(result);

  return result;
}

type AnalysisStreaming = {
  startStream: (
    url: string,
    options: RequestInit,
  ) => Promise<{ content: string; reasoning: string | null; error?: string } | null>;
  startDirectStream: (
    request: DirectStreamingRequest,
  ) => Promise<{ content: string; reasoning: string | null; error?: string } | null>;
};

export type SharedAnalysisFlowOptions = {
  endpoint: string;
  streaming: AnalysisStreaming;
  isCreditsError: (error: string | null) => boolean;
  headers?: Record<string, string>;
  direct?: {
    prepareBody: Record<string, unknown>;
    persistBody: Record<string, unknown>;
  };
  streamBody: Record<string, unknown>;
};

export type SharedAnalysisFlowResult = {
  content: string | null;
  reasoning: string | null;
  conversationId: string | null;
  error: string | null;
  requiresCredits: boolean;
};

export async function runSharedAnalysisFlow(
  options: SharedAnalysisFlowOptions,
): Promise<SharedAnalysisFlowResult> {
  const headers = options.headers ?? { 'Content-Type': 'application/json' };
  const customProvider = getCustomProvider();

  if (customProvider && options.direct) {
    const directResult = await runDirectAnalysisFlow({
      endpoint: options.endpoint,
      headers,
      provider: customProvider,
      streaming: options.streaming,
      prepareBody: options.direct.prepareBody,
      persistBody: options.direct.persistBody,
    });
    const error = directResult.error ?? null;
    const requiresCredits = options.isCreditsError(error);

    return {
      content: directResult.content ? sanitizeAnalysisContent(directResult.content) : null,
      reasoning: directResult.reasoning,
      conversationId: directResult.conversationId,
      error: requiresCredits ? null : error,
      requiresCredits,
    };
  }

  const streamResult = await options.streaming.startStream(options.endpoint, {
    method: 'POST',
    headers,
    body: JSON.stringify(options.streamBody),
  });
  const error = streamResult?.error ?? null;
  const requiresCredits = options.isCreditsError(error);

  return {
    content: streamResult?.content ? sanitizeAnalysisContent(streamResult.content) : null,
    reasoning: streamResult?.reasoning || null,
    conversationId: null,
    error: requiresCredits ? null : error,
    requiresCredits,
  };
}
