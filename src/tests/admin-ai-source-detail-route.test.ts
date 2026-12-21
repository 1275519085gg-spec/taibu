import { test } from 'node:test';
import assert from 'node:assert/strict';
import { NextRequest } from 'next/server';

process.env.NEXT_PUBLIC_SUPABASE_URL = process.env.NEXT_PUBLIC_SUPABASE_URL || 'http://localhost';
process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY || 'test-anon';

test('admin ai source PATCH should clear modelIdOverride when it matches the model key', async (t) => {
  const apiUtilsModule = require('../lib/api-utils') as any;
  const serverConfigModule = require('../lib/server/ai-config') as any;
  const originalRequireAdminUser = apiUtilsModule.requireAdminUser;
  const originalGetSystemAdminClient = apiUtilsModule.getSystemAdminClient;
  const originalClearModelCache = serverConfigModule.clearModelCache;

  let updateData: any = null;
  let cacheCleared = false;

  apiUtilsModule.requireAdminUser = async () => ({ user: { id: 'admin-1' } });
  apiUtilsModule.getSystemAdminClient = () => ({
    rpc: async () => ({ data: null, error: { message: 'rpc not found' } }),
    from: (table: string) => {
      if (table === 'ai_model_gateway_bindings') {
        return {
          select: () => ({
            eq: () => ({
              neq: () => Promise.resolve({ data: [], error: null }),
            }),
          }),
          update: (data: any) => {
            updateData = data;
            return {
              eq: () => ({
                eq: () => ({
                  select: () => ({
                    maybeSingle: async () => ({
                      data: { id: 'binding-1' },
                      error: null,
                    }),
                  }),
                }),
              }),
            };
          },
        };
      }
      return {};
    },
  });
  serverConfigModule.clearModelCache = () => {
    cacheCleared = true;
  };

  t.after(() => {
    apiUtilsModule.requireAdminUser = originalRequireAdminUser;
    apiUtilsModule.getSystemAdminClient = originalGetSystemAdminClient;
    serverConfigModule.clearModelCache = originalClearModelCache;
  });

  const { PATCH } = await import('../app/api/admin/ai-models/[id]/sources/[sourceId]/route');
  const request = new NextRequest('http://localhost/api/admin/ai-models/model-1/sources/binding-1', {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      modelIdOverride: 'gpt-5.4-mini',
    }),
  });

  const response = await PATCH(request, {
    params: Promise.resolve({ id: 'model-1', sourceId: 'binding-1' }),
  });

  assert.equal(response.status, 200);
  assert.equal(updateData.model_id_override, 'gpt-5.4-mini');
  assert.equal(cacheCleared, true);
});

test('admin ai source PATCH should reject non-string modelIdOverride', async (t) => {
  const apiUtilsModule = require('../lib/api-utils') as any;
  const serverConfigModule = require('../lib/server/ai-config') as any;
  const originalRequireAdminUser = apiUtilsModule.requireAdminUser;
  const originalGetSystemAdminClient = apiUtilsModule.getSystemAdminClient;
  const originalClearModelCache = serverConfigModule.clearModelCache;

  let rpcCalled = false;
  let cacheCleared = false;

  apiUtilsModule.requireAdminUser = async () => ({ user: { id: 'admin-1' } });
  apiUtilsModule.getSystemAdminClient = () => ({
    rpc: async () => {
      rpcCalled = true;
      return { data: null, error: null };
    },
  });
  serverConfigModule.clearModelCache = () => {
    cacheCleared = true;
  };

  t.after(() => {
    apiUtilsModule.requireAdminUser = originalRequireAdminUser;
    apiUtilsModule.getSystemAdminClient = originalGetSystemAdminClient;
    serverConfigModule.clearModelCache = originalClearModelCache;
  });

  const { PATCH } = await import('../app/api/admin/ai-models/[id]/sources/[sourceId]/route');
  const request = new NextRequest('http://localhost/api/admin/ai-models/model-1/sources/binding-1', {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      modelIdOverride: 123,
    }),
  });

  const response = await PATCH(request, {
    params: Promise.resolve({ id: 'model-1', sourceId: 'binding-1' }),
  });
  const payload = await response.json();

  assert.equal(response.status, 400);
  assert.equal(payload.error, 'modelIdOverride 必须是字符串或 null');
  assert.equal(rpcCalled, false);
  assert.equal(cacheCleared, false);
});

test('admin ai source PATCH should update and activate in one transactional rpc', async (t) => {
  const apiUtilsModule = require('../lib/api-utils') as any;
  const serverConfigModule = require('../lib/server/ai-config') as any;
  const originalRequireAdminUser = apiUtilsModule.requireAdminUser;
  const originalGetSystemAdminClient = apiUtilsModule.getSystemAdminClient;
  const originalClearModelCache = serverConfigModule.clearModelCache;

  let updateData: any = null;
  let priorityResets = 0;

  apiUtilsModule.requireAdminUser = async () => ({ user: { id: 'admin-1' } });
  apiUtilsModule.getSystemAdminClient = () => ({
    rpc: async (fn: string) => {
      if (fn === 'admin_demote_other_model_bindings') {
        priorityResets++;
        return { data: null, error: null };
      }
      return { data: null, error: { message: 'rpc not found' } };
    },
    from: () => ({
      update: (data: any) => {
        updateData = data;
        return {
          eq: () => ({
            eq: () => ({
              select: () => ({
                maybeSingle: async () => ({
                  data: { id: 'binding-1' },
                  error: null,
                }),
              }),
            }),
          }),
        };
      },
    }),
  });
  serverConfigModule.clearModelCache = () => {};

  t.after(() => {
    apiUtilsModule.requireAdminUser = originalRequireAdminUser;
    apiUtilsModule.getSystemAdminClient = originalGetSystemAdminClient;
    serverConfigModule.clearModelCache = originalClearModelCache;
  });

  const { PATCH } = await import('../app/api/admin/ai-models/[id]/sources/[sourceId]/route');
  const request = new NextRequest('http://localhost/api/admin/ai-models/model-1/sources/binding-1', {
    method: 'PATCH',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      notes: 'updated',
      isActive: true,
    }),
  });

  const response = await PATCH(request, {
    params: Promise.resolve({ id: 'model-1', sourceId: 'binding-1' }),
  });

  assert.equal(response.status, 200);
  assert.equal(updateData.notes, 'updated');
  assert.equal(updateData.priority, 0);
  assert.equal(priorityResets, 1);
});

test('admin ai source POST should promote binding through transactional rpc', async (t) => {
  const apiUtilsModule = require('../lib/api-utils') as any;
  const serverConfigModule = require('../lib/server/ai-config') as any;
  const originalRequireAdminUser = apiUtilsModule.requireAdminUser;
  const originalGetSystemAdminClient = apiUtilsModule.getSystemAdminClient;
  const originalClearModelCache = serverConfigModule.clearModelCache;

  let mainUpdateData: any = null;
  let otherUpdatesCount = 0;
  let cacheCleared = false;

  apiUtilsModule.requireAdminUser = async () => ({ user: { id: 'admin-1' } });
  apiUtilsModule.getSystemAdminClient = () => ({
    from: () => {
      return {
        select: () => ({
          eq: () => ({
            neq: () => Promise.resolve({ data: [{ id: 'other-1', priority: 0 }], error: null }),
          }),
        }),
        update: (data: any) => {
          if (data.priority === 0) {
            mainUpdateData = data;
          } else {
            otherUpdatesCount++;
          }
          return {
            eq: () => ({
              eq: () => ({
                select: () => ({
                  maybeSingle: async () => ({
                    data: { id: 'binding-1' },
                    error: null,
                  }),
                }),
              }),
              // Handle the multiple eq in the loop
              update: () => {
                otherUpdatesCount++;
                return { eq: () => Promise.resolve({ error: null }) };
              }
            }),
          };
        },
      };
    },
  });
  serverConfigModule.clearModelCache = () => {
    cacheCleared = true;
  };

  t.after(() => {
    apiUtilsModule.requireAdminUser = originalRequireAdminUser;
    apiUtilsModule.getSystemAdminClient = originalGetSystemAdminClient;
    serverConfigModule.clearModelCache = originalClearModelCache;
  });

  const { POST } = await import('../app/api/admin/ai-models/[id]/sources/[sourceId]/route');
  const response = await POST(new NextRequest('http://localhost/api/admin/ai-models/model-1/sources/binding-1', {
    method: 'POST',
  }), {
    params: Promise.resolve({ id: 'model-1', sourceId: 'binding-1' }),
  });

  assert.equal(response.status, 200);
  assert.equal(mainUpdateData.priority, 0);
  assert.equal(mainUpdateData.is_enabled, true);
  assert.ok(otherUpdatesCount >= 1);
  assert.equal(cacheCleared, true);
});
