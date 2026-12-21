import { NextRequest, NextResponse } from 'next/server';
import { createAnonClient } from '@/lib/api-utils';
import { setSessionCookies } from '@/lib/auth-session';

/**
 * 局域网一键以系统管理员身份登录（仅开发环境）。
 *
 * 用途：同一局域网内的手机/平板直接访问 `http://<LAN IP>:3000/api/dev/lan-admin-login`，
 * 即可完成管理员登录并跳转到首页，无需手动输入账号密码。
 *
 * 安全边界：
 * - 生产环境（NODE_ENV=production）直接 404；
 * - 仅允许来自回环 / 私有网段（10.x / 172.16-31.x / 192.168.x）的请求；
 * - 凭据只从服务端环境变量读取，不下发到客户端。
 */

const PRIVATE_IPV4 = [
  /^127\./,
  /^10\./,
  /^192\.168\./,
  /^172\.(1[6-9]|2\d|3[01])\./,
];

function isLanAddress(ip: string | null): boolean {
  if (!ip) return false;
  const normalized = ip.trim().replace(/^\[|\]$/g, '');
  if (normalized === '::1' || normalized === '::ffff:127.0.0.1') return true;
  if (normalized.startsWith('::ffff:')) {
    return isLanAddress(normalized.slice('::ffff:'.length));
  }
  return PRIVATE_IPV4.some((pattern) => pattern.test(normalized));
}

function getClientIp(request: NextRequest): string | null {
  const forwarded = request.headers.get('x-forwarded-for');
  if (forwarded) {
    return forwarded.split(',')[0]?.trim() || null;
  }
  const realIp = request.headers.get('x-real-ip');
  if (realIp) {
    return realIp.trim();
  }
  // Next 16 已移除 request.ip，退回用 Host 推断来源主机
  const host = request.headers.get('host');
  if (host) {
    const hostname = host.replace(/:\d+$/, '');
    return hostname === 'localhost' ? '127.0.0.1' : hostname;
  }
  return null;
}

export async function GET(request: NextRequest) {
  if (process.env.NODE_ENV === 'production') {
    return NextResponse.json({ error: 'Not Found' }, { status: 404 });
  }

  const ip = getClientIp(request);
  if (!isLanAddress(ip)) {
    return NextResponse.json({ error: '仅允许局域网访问' }, { status: 403 });
  }

  const email = process.env.SUPABASE_SYSTEM_ADMIN_EMAIL;
  const password = process.env.SUPABASE_SYSTEM_ADMIN_PASSWORD;
  if (!email || !password) {
    return NextResponse.json({ error: '缺少 SUPABASE_SYSTEM_ADMIN_EMAIL / PASSWORD 配置' }, { status: 500 });
  }

  const client = createAnonClient();
  const { data, error } = await client.auth.signInWithPassword({ email, password });

  if (error || !data.session) {
    return NextResponse.json(
      { error: '管理员登录失败', detail: error?.message ?? '未获取到会话' },
      { status: 401 }
    );
  }

  // 目标地址用请求的 Host 拼，避免 Next 默认成 localhost 导致手机端跳错地址
  const host = request.headers.get('host') || new URL(request.url).host;
  const protocol = request.headers.get('x-forwarded-proto')?.split(',')[0]?.trim() || 'http';
  const redirectParam = request.nextUrl.searchParams.get('redirect');
  const path = redirectParam && redirectParam.startsWith('/') && !redirectParam.startsWith('//')
    ? redirectParam
    : '/';
  const target = new URL(path, `${protocol}://${host}`);
  const response = NextResponse.redirect(target);
  setSessionCookies(response, data.session);
  return response;
}
