import test from 'node:test';
import assert from 'node:assert/strict';

process.env.NEXT_PUBLIC_SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL || 'http://localhost';
process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || 'test-anon';

test('loadHistorySummariesPage should throw when history summaries request fails', async (t) => {
  const originalFetch = global.fetch;
  const modulePath = require.resolve('../lib/history/client');

  global.fetch = (async () => new Response(JSON.stringify({
    error: '加载历史记录失败',
  }), {
    status: 500,
    headers: { 'Content-Type': 'application/json' },
  })) as typeof global.fetch;

  t.after(() => {
    global.fetch = originalFetch;
    delete require.cache[modulePath];
  });

  delete require.cache[modulePath];
  const { loadHistorySummariesPage } = require('../lib/history/client') as typeof import('../lib/history/client');

  await assert.rejects(
    () => loadHistorySummariesPage('mbti'),
    /加载历史记录失败/u,
  );
});

test('restoring liuyao history replaces an older result in persistent browser storage', (t) => {
  const values = new Map<string, string>();
  const sessionValues = new Map<string, string>();
  const originalWindow = Object.getOwnPropertyDescriptor(globalThis, 'window');
  Object.defineProperty(globalThis, 'window', {
    configurable: true,
    value: {
      localStorage: {
        getItem: (key: string) => values.get(key) ?? null,
        setItem: (key: string, value: string) => values.set(key, value),
      },
      sessionStorage: {
        getItem: (key: string) => sessionValues.get(key) ?? null,
        setItem: (key: string, value: string) => sessionValues.set(key, value),
      },
    },
  });
  t.after(() => {
    if (originalWindow) Object.defineProperty(globalThis, 'window', originalWindow);
    else Reflect.deleteProperty(globalThis, 'window');
  });

  const { applyHistoryRestorePayload } = require('../lib/history/client') as typeof import('../lib/history/client');
  const { readPersistentSessionJSON, writePersistentSessionJSON } = require('../lib/cache/persistent-session-storage') as typeof import('../lib/cache/persistent-session-storage');
  writePersistentSessionJSON('liuyao_result', { divinationId: 'old', question: '' });
  const restoredResult = { divinationId: 'original', question: '合作能成吗', yongShenTargets: ['官鬼'] };
  const path = applyHistoryRestorePayload({ sessionKey: 'liuyao_result', detailPath: '/liuyao/result', sessionData: restoredResult });
  assert.equal(path, '/liuyao/result');
  assert.deepEqual(readPersistentSessionJSON('liuyao_result'), restoredResult);
});

test('deleteHistorySummary should throw when delete request fails', async (t) => {
  const originalFetch = global.fetch;
  const modulePath = require.resolve('../lib/history/client');

  global.fetch = (async () => new Response(JSON.stringify({
    error: '删除历史记录失败',
  }), {
    status: 500,
    headers: { 'Content-Type': 'application/json' },
  })) as typeof global.fetch;

  t.after(() => {
    global.fetch = originalFetch;
    delete require.cache[modulePath];
  });

  delete require.cache[modulePath];
  const { deleteHistorySummary } = require('../lib/history/client') as typeof import('../lib/history/client');

  await assert.rejects(
    () => deleteHistorySummary('mbti', 'history-1'),
    /删除历史记录失败/u,
  );
});
