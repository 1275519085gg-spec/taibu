/**
 * 校验 MiniMax 网关 / 模型配置是否加载正确。
 *
 * - 从环境变量读取 NEWAPI_API_KEY（不再硬编码）。
 * - 不打印 Key，只打印"是否已加载""前缀长度"做冒烟检测。
 * - 调用项目内部的 getModelsAsync / getDefaultModelConfigAsync 走真实加载链。
 */

async function run() {
  const apiKey = process.env.NEWAPI_API_KEY;
  const baseUrl = process.env.NEWAPI_BASE_URL;

  const safePreview = (k) => {
    if (!k) return null;
    return { loaded: true, length: k.length, prefix: k.slice(0, 7) };
  };

  console.log('NEWAPI_BASE_URL =', baseUrl || '(empty)');
  console.log('NEWAPI_API_KEY =', safePreview(apiKey));

  if (!apiKey) {
    console.error('❌ NEWAPI_API_KEY 未设置，无法继续。请检查 .env 并重启 dev。');
    process.exit(1);
  }

  const { getDefaultModelConfigAsync, getModelsAsync } = await import('./src/lib/server/ai-config.ts');
  const models = await getModelsAsync();
  console.log('Models total:', models.length);

  const defaultModel = await getDefaultModelConfigAsync('chat');
  console.log('Default model:', defaultModel ? defaultModel.id : 'undefined');

  const { hasAvailableSource } = await import('./src/lib/ai/source-runtime.ts');
  if (models.length > 0) {
    const m = models[0];
    console.log('First model id:', m.id, 'vendor:', m.vendor);
    console.log('First model has available source:', hasAvailableSource(m));
    console.log('First model sources count:', (m.sources || []).length);
    for (const s of m.sources || []) {
      console.log('  source:', s.sourceKey, 'apiUrl:', s.apiUrl, 'apiKeyEnvVar:', s.apiKeyEnvVar);
    }
  } else {
    console.error('❌ 没有加载到任何模型，检查 MINGAI_FALLBACK_MODELS_JSON 是否设置。');
  }
}

run().catch((e) => {
  console.error('脚本异常：', e?.message || e);
  process.exit(2);
});
