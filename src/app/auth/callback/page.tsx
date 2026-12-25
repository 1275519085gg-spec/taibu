'use client';

import { useEffect, useState } from 'react';
import { useRouter } from 'next/navigation';
import Link from 'next/link';

/**
 * Magic Link / Email OTP 落地页。
 *
 * Supabase magic link 把用户跳到 `${origin}/auth/callback`，
 * 把 access_token / refresh_token 放在 URL hash 里（或 PKCE 模式下用 ?code=）。
 *
 * 项目前端用一个走 /api/auth 的自定义 supabase shim，没有 @supabase/supabase-js
 * 浏览器侧的 detectSessionInUrl，因此需要这个页面手动：
 * 1. 从 URL hash / query 取出 token
 * 2. POST /api/auth { action: 'magicLinkConsume', access_token, refresh_token }
 *    服务器验证后调用 setSessionCookies(response, session) 把 sb-access-token / sb-refresh-token 写入浏览器
 * 3. 清掉 hash 后 redirect 到首页
 *
 * 失败时把错误消息回写到 ?error= 让首页 / Toast 显示。
 */
export default function AuthCallbackPage() {
  const router = useRouter();
  const [showLegacyLogin, setShowLegacyLogin] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let cancelled = false;

    async function consume() {
      const hashParams = new URLSearchParams(
        window.location.hash.startsWith('#')
          ? window.location.hash.slice(1)
          : window.location.hash,
      );
      const queryParams = new URLSearchParams(window.location.search);

      const oneAuthError = queryParams.get('oneauth_error');
      if (oneAuthError) {
        setShowLegacyLogin(oneAuthError === 'existing');
        setError(oneAuthError === 'existing'
          ? '此邮箱已有太卜账号，请使用原登录方式。'
          : 'OneAuth 登录未完成，请返回首页重试。');
        return;
      }

      const accessToken = hashParams.get('access_token');
      const refreshToken = hashParams.get('refresh_token');
      const errorDescription =
        hashParams.get('error_description') || queryParams.get('error_description');
      const pkceCode = queryParams.get('code');

      // Supabase 把错误放在 hash 里（如过期链接）
      if (errorDescription) {
        setError(decodeURIComponent(errorDescription));
        return;
      }

      try {
        let payload: Record<string, unknown>;
        if (accessToken && refreshToken) {
          payload = {
            action: 'magicLinkConsume',
            access_token: accessToken,
            refresh_token: refreshToken,
          };
        } else if (pkceCode) {
          payload = { action: 'exchangeCodeForSession', code: pkceCode };
        } else {
          setError('链接无效或已过期，请重新发起登录或注册');
          return;
        }

        const res = await fetch('/api/auth', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(payload),
        });
        const json = await res.json().catch(() => ({}));
        if (cancelled) return;

        if (json?.error) {
          setError(json.error.message || '登录失败，请重试');
          return;
        }

        // 清掉 hash，避免刷新再次触发
        window.history.replaceState(
          null,
          '',
          window.location.pathname + window.location.search,
        );
        // 兜底默认 1s 后跳首页，触发 middleware 重读 cookie
        const next = queryParams.get('next') || '/';
        setTimeout(() => router.replace(next), 50);
      } catch (err) {
        if (!cancelled) {
          setError(err instanceof Error ? err.message : String(err));
        }
      }
    }

    consume();
    return () => {
      cancelled = true;
    };
  }, [router]);

  return (
    <main
      style={{
        minHeight: '100dvh',
        display: 'flex',
        alignItems: 'center',
        justifyContent: 'center',
        padding: '24px',
        fontFamily: 'system-ui, -apple-system, "Segoe UI", sans-serif',
      }}
    >
      <div style={{ maxWidth: 420, textAlign: 'center' }}>
        {error ? (
          <>
            <h1 style={{ fontSize: 20, marginBottom: 12 }}>登录失败</h1>
            <p style={{ color: '#666', lineHeight: 1.6 }}>{error}</p>
            {showLegacyLogin && <p className="mt-4"><Link href="/auth/login" className="text-accent underline">使用原账号登录</Link></p>}
            <button
              type="button"
              onClick={() => router.replace('/')}
              style={{
                marginTop: 20,
                padding: '8px 18px',
                border: '1px solid #ccc',
                borderRadius: 8,
                background: 'transparent',
                cursor: 'pointer',
              }}
            >
              返回首页
            </button>
          </>
        ) : (
          <>
            <h1 style={{ fontSize: 20, marginBottom: 12 }}>正在登录…</h1>
            <p style={{ color: '#666' }}>请稍候，浏览器正在完成身份校验。</p>
          </>
        )}
      </div>
    </main>
  );
}
