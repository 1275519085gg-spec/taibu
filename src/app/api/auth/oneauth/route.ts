import { type NextRequest, NextResponse } from 'next/server';
import { jsonError } from '@/lib/api-utils';
import { beginOneAuthLogin, getOneAuthAppOrigin, ONEAUTH_CALLBACK_PATH, ONEAUTH_STATE_COOKIE, ONEAUTH_STATE_TTL } from '@/lib/oauth/oneauth';

export const dynamic = 'force-dynamic';

export function GET(request: NextRequest) {
  const origin = getOneAuthAppOrigin();
  if (!origin) return new NextResponse(null, { status: 303, headers: { Location: '/auth/login', 'Cache-Control': 'no-store' } });

  const login = beginOneAuthLogin(origin, request.nextUrl.searchParams.get('returnTo'));
  if (!login) return jsonError('登录请求过多，请稍后重试', 503);

  const response = NextResponse.redirect(login.location, 303);
  response.headers.set('Cache-Control', 'no-store');
  response.cookies.set(ONEAUTH_STATE_COOKIE, login.state, {
    httpOnly: true,
    secure: true,
    sameSite: 'lax',
    path: ONEAUTH_CALLBACK_PATH,
    maxAge: ONEAUTH_STATE_TTL,
  });
  return response;
}
