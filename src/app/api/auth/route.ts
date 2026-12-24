import { NextRequest, NextResponse } from 'next/server';
import type { Session } from '@supabase/supabase-js';
import { createAnonClient, createAuthedClient, getAuthAdminClient, getSystemAdminClient } from '@/lib/api-utils';
import { getClientIP } from '@/lib/rate-limit';
import {
  ACCESS_COOKIE,
  REFRESH_COOKIE,
  resolveSessionFromTokens,
  type SessionResolutionError,
  setSessionCookies,
} from '@/lib/auth-session';

type AuthAction =
  | 'signInWithPassword'
  | 'signUp'
  | 'signUpAndSignIn'
  | 'signOut'
  | 'updateUser'
  | 'resetPasswordForEmail'
  | 'signInWithOtp'
  | 'magicLinkConsume'
  | 'exchangeCodeForSession'
  | 'verifyOtp'
  | 'resetPasswordWithOtp'
  | 'getUser'
  | 'getSession'
  | 'checkLoginAttempts'
  | 'recordLoginAttempt';

function authSuccess(data: unknown, status = 200) {
  return NextResponse.json({ data, error: null }, { status });
}

function authFailure(message: string, status = 400, code?: string) {
  return NextResponse.json(
    {
      data: null,
      error: code ? { message, code } : { message },
    },
    { status }
  );
}

async function resolveSession(request: NextRequest): Promise<{
  session: Session | null;
  refreshed: boolean;
  error: SessionResolutionError | null;
}> {
  const bearer = request.headers.get('authorization');
  const bearerToken = bearer?.replace(/Bearer\s+/i, '') || null;
  return resolveSessionFromTokens(createAnonClient(), {
    accessToken: bearerToken || request.cookies.get(ACCESS_COOKIE)?.value || null,
    refreshToken: request.cookies.get(REFRESH_COOKIE)?.value || null,
  });
}

export async function GET(request: NextRequest) {
  const { session, refreshed, error } = await resolveSession(request);
  if (error) {
    return authFailure(error.message, error.status, error.code);
  }
  const response = authSuccess({ session, user: session?.user ?? null });
  if (refreshed) {
    setSessionCookies(response, session);
  }
  return response;
}

export async function POST(request: NextRequest) {
  let payload: Record<string, unknown>;
  try {
    payload = (await request.json()) as Record<string, unknown>;
  } catch {
    return authFailure('Invalid JSON payload', 400);
  }

  const action = String(payload.action || '') as AuthAction;
  if (!action) return authFailure('Missing auth action', 400);

  const anonymousClient = createAnonClient();

  switch (action) {
    case 'signInWithPassword': {
      const email = String(payload.email || '');
      const password = String(payload.password || '');
      const { data, error } = await anonymousClient.auth.signInWithPassword({ email, password });
      if (error) return authFailure(error.message, 401, error.code);
      const response = authSuccess(data);
      setSessionCookies(response, data.session);
      return response;
    }
    case 'signUp': {
      const email = String(payload.email || '');
      const password = String(payload.password || '');
      const options = (payload.options as Record<string, unknown> | undefined) || undefined;
      const { data, error } = await anonymousClient.auth.signUp({ email, password, options });
      if (error) return authFailure(error.message, 400, error.code);
      const response = authSuccess(data);
      if (data.session) {
        setSessionCookies(response, data.session);
      }
      return response;
    }
    case 'signUpAndSignIn': {
      // 仅当 NEXT_PUBLIC_TAIBU_DIRECT_SIGNUP=true 启用：LAN demo / 不走 OTP。
      // 用 service role（admin）createUser + email_confirm=true，
      // 跳过 Supabase Dashboard 上「Enable email confirmations」的开关
      // —— 也不发任何邮件，所以也不再撞 IP 邮件限速。
      // 然后匿名 client 走 signInWithPassword 拿到 session，设 cookie 完成登录。
      if (process.env.NEXT_PUBLIC_TAIBU_DIRECT_SIGNUP !== 'true') {
        return authFailure(
          'Direct signup is disabled. Set NEXT_PUBLIC_TAIBU_DIRECT_SIGNUP=true or use the verification-code flow.',
          403,
          'DIRECT_SIGNUP_DISABLED',
        );
      }

      // This flow uses the privileged Auth admin API. Enforce a durable daily
      // per-IP limit first; fail closed so a database/config error cannot turn
      // the public signup route into an unbounded account-creation endpoint.
      const clientIp = getClientIP(request);
      if (clientIp === 'unknown') {
        return authFailure('Unable to verify client address', 400, 'CLIENT_ADDRESS_REQUIRED');
      }
      const { data: signupLimit, error: signupLimitError } = await getSystemAdminClient()
        .rpc('consume_signup_slot_as_admin', { p_identifier: clientIp });
      if (signupLimitError || !signupLimit?.allowed) {
        return authFailure(
          signupLimitError ? 'Account creation is temporarily unavailable. Please try again later.' : 'Too many accounts created from this network. Try again tomorrow.',
          signupLimitError ? 503 : 429,
          signupLimitError ? 'SIGNUP_LIMIT_UNAVAILABLE' : 'SIGNUP_RATE_LIMITED',
        );
      }

      const email = String(payload.email || '');
      const password = String(payload.password || '');
      const nickname = String(payload.nickname || '');
      if (!email || !password) return authFailure('Missing email or password', 400);

      const adminClient = getAuthAdminClient();
      if (!adminClient) {
        return authFailure('Auth admin client not configured', 500);
      }

      // 1) 用 service role 创建用户，email_confirm=true 绕过任何确认流程
      const { data: createData, error: createError } = await adminClient.auth.admin.createUser({
        email,
        password,
        email_confirm: true,
        user_metadata: { nickname: nickname || '命理爱好者' },
      });
      if (createError || !createData?.user) {
        return authFailure(createError?.message || 'createUser failed', 400, createError?.code);
      }

      // 2) 同步在 public.users 创建业务行（默认 free + 1 次 AI 积分）。
      //    没有 trigger 兜底，这里手动 upsert。失败不影响登录（auth.users 已建），
      //    但业务侧 (membership/credits) 后续可能回退成 null。
      try {
        await adminClient.from('users').upsert({
          id: createData.user.id,
          membership: 'free',
          ai_chat_count: 1,
        }, { onConflict: 'id' });
      } catch (publicUserErr) {
        // best-effort，不阻塞登录；记一行日志便于排查
        console.warn('[signUpAndSignIn] public.users upsert failed:', publicUserErr);
      }

      // 3) 拿到 session（admin createUser 不返回 session），用 anon client 走密码登录
      const { data: signinData, error: signinError } = await anonymousClient.auth.signInWithPassword({
        email,
        password,
      });
      if (signinError || !signinData?.session) {
        // 用户已创建但 sign-in 失败：告知用户去登录页手动登录
        return authFailure(
          signinError?.message || 'Account created but auto sign-in failed. Please log in manually.',
          500,
          signinError?.code,
        );
      }

      const response = authSuccess({ user: signinData.user, session: signinData.session });
      setSessionCookies(response, signinData.session);
      return response;
    }
    case 'signOut': {
      // 客户端登出：清 cookie 是底线。即使 Supabase 会话解析失败（缓存穿透、
      // 网络抖动、token 真失效），用户点退出就是想登出；不能让 cookie 留下，
      // 否则下次还能假冒会话。
      const { session, error: sessionError } = await resolveSession(request);

      let supabaseSignOutError: string | null = null;
      if (!sessionError && session?.access_token) {
        try {
          const client = createAuthedClient(session.access_token);
          const { error: signOutError } = await client.auth.signOut();
          if (signOutError) supabaseSignOutError = signOutError.message;
        } catch (err) {
          // 远端 logout 失败不阻塞本地登出，仅记录到 warning 字段
          supabaseSignOutError = err instanceof Error ? err.message : String(err);
        }
      }

      const response = authSuccess({
        signedOut: true,
        ...(supabaseSignOutError
          ? { warning: `Supabase signOut 失败: ${supabaseSignOutError}` }
          : null),
      });
      setSessionCookies(response, null);
      return response;
    }
    case 'updateUser': {
      const { session, error: sessionError } = await resolveSession(request);
      if (sessionError) return authFailure(sessionError.message, sessionError.status, sessionError.code);
      if (!session?.access_token) return authFailure('Unauthorized', 401);

      const attributes = (payload.attributes as Record<string, unknown> | undefined) || {};
      const client = createAuthedClient(session.access_token);
      const { data, error: updateUserError } = await client.auth.updateUser(attributes);
      if (updateUserError) return authFailure(updateUserError.message, 400, updateUserError.code);
      return authSuccess(data);
    }
    case 'resetPasswordForEmail': {
      const email = String(payload.email || '');
      const options = (payload.options as Record<string, unknown> | undefined) || undefined;
      const { data, error } = await anonymousClient.auth.resetPasswordForEmail(email, options);
      if (error) return authFailure(error.message, 400, error.code);
      return authSuccess(data);
    }
    case 'signInWithOtp': {
      const params = (payload.params as Record<string, unknown> | undefined) || {};
      const { data, error } = await anonymousClient.auth.signInWithOtp(params as Parameters<typeof anonymousClient.auth.signInWithOtp>[0]);
      if (error) return authFailure(error.message, 400, error.code);
      return authSuccess(data);
    }
    case 'magicLinkConsume': {
      // Magic Link 落地：用户从邮箱点击后会跳到 /auth/callback#access_token=...&refresh_token=...
      // 前端 shim 不带浏览器侧 Supabase detectSessionInUrl，由这个 action 兜底：
      // 1) 用 anon client 校验 access_token 是否有效（getUser）
      // 2) 通过则 build Session 并 setSessionCookies，把 sb-access-token / sb-refresh-token 写入浏览器
      // 3) 失败时回传 message，让前端 fallback 到邮箱+密码 / 重新发起登录
      const accessToken = String(payload.access_token || '');
      const refreshToken = String(payload.refresh_token || '');
      if (!accessToken || !refreshToken) {
        return authFailure('Magic Link 缺少 access_token / refresh_token', 400);
      }

      const { data: userData, error: userError } = await anonymousClient.auth.getUser(accessToken);
      if (userError || !userData?.user) {
        return authFailure(
          userError?.message || 'Magic Link 已过期或无效，请重新登录',
          401,
          userError?.code,
        );
      }

      const session: Session = {
        access_token: accessToken,
        refresh_token: refreshToken,
        token_type: 'bearer',
        expires_in: 3600,
        expires_at: Math.floor(Date.now() / 1000) + 3600,
        user: userData.user,
      };

      const response = authSuccess({ user: userData.user, session });
      setSessionCookies(response, session);
      return response;
    }
    case 'exchangeCodeForSession': {
      // PKCE 模式的 magic link：链接里只有 ?code=...，token 是临时短码。
      // 用 supabase-js 的 exchangeCodeForSession 把 code 换成完整 session（也会自动落 cookies）。
      const code = String(payload.code || '');
      if (!code) return authFailure('Missing PKCE code', 400);
      const { data, error } = await anonymousClient.auth.exchangeCodeForSession(code);
      if (error || !data?.session) {
        return authFailure(error?.message || '兑换会话失败', 400, error?.code);
      }
      const response = authSuccess({ user: data.session.user, session: data.session });
      setSessionCookies(response, data.session);
      return response;
    }
    case 'verifyOtp': {
      const params = (payload.params as Record<string, unknown> | undefined) || {};
      const { data, error } = await anonymousClient.auth.verifyOtp(params as unknown as Parameters<typeof anonymousClient.auth.verifyOtp>[0]);
      if (error) return authFailure(error.message, 400, error.code);
      const response = authSuccess(data);
      if (data.session) {
        setSessionCookies(response, data.session);
      }
      return response;
    }
    case 'resetPasswordWithOtp': {
      const email = String(payload.email || '');
      const token = String(payload.token || '');
      const newPassword = String(payload.newPassword || '');
      if (!email || !token || !newPassword) {
        return authFailure('Missing reset password parameters', 400);
      }

      const isolatedClient = createAnonClient();
      const verifyResult = await isolatedClient.auth.verifyOtp({
        email,
        token,
        type: 'recovery',
      });
      if (verifyResult.error) {
        return authFailure(verifyResult.error.message, 400, verifyResult.error.code);
      }

      const updateResult = await isolatedClient.auth.updateUser({
        password: newPassword,
      });
      if (updateResult.error) {
        return authFailure(updateResult.error.message, 400, updateResult.error.code);
      }

      await isolatedClient.auth.signOut();
      return authSuccess({ success: true });
    }
    case 'getUser': {
      const explicitToken = typeof payload.token === 'string' ? payload.token : null;
      if (explicitToken) {
        const { data, error } = await anonymousClient.auth.getUser(explicitToken);
        if (error) return authFailure(error.message, 401, error.code);
        return authSuccess(data);
      }
      const { session, refreshed, error: sessionError } = await resolveSession(request);
      if (sessionError) return authFailure(sessionError.message, sessionError.status, sessionError.code);
      if (!session?.access_token) return authSuccess({ user: null });
      const { data, error: userError } = await anonymousClient.auth.getUser(session.access_token);
      if (userError) return authFailure(userError.message, 401, userError.code);
      const response = authSuccess(data);
      if (refreshed) {
        setSessionCookies(response, session);
      }
      return response;
    }
    case 'getSession': {
      const { session, refreshed, error } = await resolveSession(request);
      if (error) return authFailure(error.message, error.status, error.code);
      const response = authSuccess({ session, user: session?.user ?? null });
      if (refreshed) {
        setSessionCookies(response, session);
      }
      return response;
    }
    case 'checkLoginAttempts': {
      const email = String(payload.email || '').trim();
      if (!email) return authFailure('Missing email', 400);

      const { data, error } = await anonymousClient.rpc('check_login_attempts', {
        p_email: email,
      });
      if (error) return authFailure(error.message, 500, error.code);

      const maxAttempts = 5;
      const failedAttempts = (data as Array<{ failed_count: number }> | null)?.[0]?.failed_count || 0;
      return authSuccess({
        blocked: failedAttempts >= maxAttempts,
        remainingAttempts: Math.max(0, maxAttempts - failedAttempts),
      });
    }
    case 'recordLoginAttempt': {
      const email = String(payload.email || '').trim();
      const success = Boolean(payload.success);
      if (!email) return authFailure('Missing email', 400);

      const { error } = await anonymousClient.rpc('record_login_attempt', {
        p_email: email,
        p_success: success,
      });
      if (error) return authFailure(error.message, 500, error.code);

      return authSuccess({ success: true });
    }
    default:
      return authFailure(`Unsupported auth action: ${action}`, 400);
  }
}
