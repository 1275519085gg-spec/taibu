/**
 * Session cookie 共享工具
 *
 * 从 /api/auth/route.ts 提取，供 OAuth 回调等场景复用
 */
import { NextResponse } from 'next/server';
import type { Session, User } from '@supabase/supabase-js';

export const ACCESS_COOKIE = 'sb-access-token';
export const REFRESH_COOKIE = 'sb-refresh-token';

export type SessionResolutionError = {
  message: string;
  status: number;
  code?: string;
};

type SessionCookieWriter = {
  set: (name: string, value: string, options: {
    httpOnly: boolean;
    secure: boolean;
    sameSite: 'lax';
    path: string;
    maxAge: number;
  }) => unknown;
  delete: (name: string) => unknown;
};

export function buildSessionFromUser(
  user: User,
  accessToken: string,
  refreshToken: string,
): Session {
  const expiresAt = Math.floor(Date.now() / 1000) + 3600;
  return {
    access_token: accessToken,
    refresh_token: refreshToken,
    token_type: 'bearer',
    expires_in: 3600,
    expires_at: expiresAt,
    user,
  };
}

type AuthSessionResolverClient = {
  auth: {
    getUser: (accessToken: string) => Promise<{
      data: { user: User | null };
      error: unknown;
    }>;
    refreshSession: (tokens: { refresh_token: string }) => Promise<{
      data: { session: Session | null };
      error: unknown;
    }>;
  };
};

const AUTH_CREDENTIAL_ERROR_PATTERNS = [
  'jwt',
  'token',
  'session',
  'expired',
  'invalid',
  'refresh token',
  'user from sub claim in jwt',
  'auth session missing',
] as const;

function getErrorString(error: unknown, key: string): string | null {
  if (!error || typeof error !== 'object' || !(key in error)) {
    return null;
  }

  const value = (error as Record<string, unknown>)[key];
  return typeof value === 'string' && value.trim().length > 0 ? value : null;
}

function getErrorNumber(error: unknown, key: string): number | null {
  if (!error || typeof error !== 'object' || !(key in error)) {
    return null;
  }

  const value = (error as Record<string, unknown>)[key];
  return typeof value === 'number' && Number.isFinite(value) ? value : null;
}

export function isCredentialAuthError(error: unknown): boolean {
  const status = getErrorNumber(error, 'status') ?? getErrorNumber(error, 'statusCode');
  if (status != null && status >= 400 && status < 500) {
    return true;
  }

  const message = getErrorString(error, 'message')?.toLowerCase() ?? '';
  const code = getErrorString(error, 'code')?.toLowerCase() ?? '';
  return AUTH_CREDENTIAL_ERROR_PATTERNS.some((pattern) => message.includes(pattern) || code.includes(pattern));
}

export function normalizeSessionResolutionError(
  error: unknown,
  fallbackMessage = '认证服务异常，请稍后重试',
): SessionResolutionError {
  const message = getErrorString(error, 'message') ?? fallbackMessage;
  const code = getErrorString(error, 'code') ?? undefined;
  const rawStatus = getErrorNumber(error, 'status') ?? getErrorNumber(error, 'statusCode');
  const status = rawStatus != null && rawStatus >= 500 ? rawStatus : 503;

  return code ? { message, status, code } : { message, status };
}

/**
 * 模块级 session 解析缓存。
 *
 * 动机：`/api/conversations/[id]?snapshot=analysis` 等接口会被前端
 * 轮询，每秒 1~2 次；`resolveSessionFromTokens` 每次都会打一次
 * Supabase `auth.getUser`，高峰期容易触发间歇性 5xx / 网络抖动，
 * 进而被 `getAuthContext` 当成 401 返回「请先登录」。
 *
 * 方案：对成功解析的 session 做 30s（默认）+ LRU 的内存缓存，
 * 键是 access_token。同 token 在 TTL 内复用结果，不打 Supabase。
 *
 * 仅缓存成功结果；失败仍走原路径（fail-fast）。
 * 同一 token 多次刷新后被新 access_token 替换，老 key 由 LRU 自然淘汰。
 */

type SessionCacheEntry = { session: Session; expiresAt: number };

const SESSION_CACHE_TTL_MS = (() => {
  const raw = Number(process.env.AUTH_SESSION_CACHE_TTL_MS);
  return Number.isFinite(raw) && raw > 0 ? raw : 30_000;
})();

const SESSION_CACHE_MAX = (() => {
  const raw = Number(process.env.AUTH_SESSION_CACHE_MAX);
  return Number.isFinite(raw) && raw > 0 ? raw : 500;
})();

const sessionCache = new Map<string, SessionCacheEntry>();

function sessionCacheGet(key: string): Session | null {
  const entry = sessionCache.get(key);
  if (!entry) return null;
  if (entry.expiresAt <= Date.now()) {
    sessionCache.delete(key);
    return null;
  }
  // LRU touch: 移到末尾，让真正老的先淘汰
  sessionCache.delete(key);
  sessionCache.set(key, entry);
  return entry.session;
}

function sessionCacheSet(key: string, session: Session) {
  if (!key) return;
  if (!sessionCache.has(key) && sessionCache.size >= SESSION_CACHE_MAX) {
    const oldest = sessionCache.keys().next().value;
    if (oldest !== undefined) sessionCache.delete(oldest);
  }
  sessionCache.set(key, {
    session,
    expiresAt: Date.now() + SESSION_CACHE_TTL_MS,
  });
}

export function clearSessionCache(token?: string) {
  if (token) {
    sessionCache.delete(token);
    return;
  }
  sessionCache.clear();
}

export async function resolveSessionFromTokens(
  client: AuthSessionResolverClient,
  tokens: {
    accessToken?: string | null;
    refreshToken?: string | null;
  },
): Promise<{ session: Session | null; refreshed: boolean; error: SessionResolutionError | null }> {
  const accessToken = tokens.accessToken || null;
  const refreshToken = tokens.refreshToken || null;
  let resolutionError: SessionResolutionError | null = null;

  // 命中缓存：直接复用上一次解析结果，省一次 Supabase auth.getUser。
  if (accessToken) {
    const cached = sessionCacheGet(accessToken);
    if (cached) {
      return { session: cached, refreshed: false, error: null };
    }
  }

  if (accessToken) {
    const { data, error } = await client.auth.getUser(accessToken);
    if (!error && data.user) {
      const session = buildSessionFromUser(data.user, accessToken, refreshToken || '');
      sessionCacheSet(session.access_token, session);
      return {
        session,
        refreshed: false,
        error: null,
      };
    }

    if (error && !isCredentialAuthError(error)) {
      resolutionError = normalizeSessionResolutionError(error);
    }
  }

  if (refreshToken) {
    const { data, error } = await client.auth.refreshSession({
      refresh_token: refreshToken,
    });
    if (!error && data.session) {
      sessionCacheSet(data.session.access_token, data.session);
      return {
        session: data.session,
        refreshed: true,
        error: null,
      };
    }

    if (error && !isCredentialAuthError(error)) {
      resolutionError = normalizeSessionResolutionError(error);
    }
  }

  return { session: null, refreshed: false, error: resolutionError };
}

function applySessionCookies(writer: SessionCookieWriter, session: Session | null) {
  const secure = process.env.NODE_ENV === 'production';

  if (!session) {
    writer.delete(ACCESS_COOKIE);
    writer.delete(REFRESH_COOKIE);
    return;
  }

  writer.set(ACCESS_COOKIE, session.access_token, {
    httpOnly: true,
    secure,
    sameSite: 'lax',
    path: '/',
    maxAge: Math.max(60, session.expires_in ?? 3600),
  });
  writer.set(REFRESH_COOKIE, session.refresh_token, {
    httpOnly: true,
    secure,
    sameSite: 'lax',
    path: '/',
    maxAge: 60 * 60 * 24 * 30,
  });
}

export function writeSessionCookies(cookieStore: SessionCookieWriter, session: Session | null) {
  applySessionCookies(cookieStore, session);
}

export function setSessionCookies(response: NextResponse, session: Session | null) {
  applySessionCookies(response.cookies, session);
}
