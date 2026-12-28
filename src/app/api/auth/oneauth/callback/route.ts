import { type NextRequest, NextResponse } from 'next/server';
import { createAnonClient, getAuthAdminClient, jsonError } from '@/lib/api-utils';
import { setSessionCookies } from '@/lib/auth-session';
import { ensureUserRecordRow } from '@/lib/user/profile-record';
import { consumeOneAuthLogin, getOneAuthAppOrigin, ONEAUTH_CALLBACK_PATH, ONEAUTH_STATE_COOKIE, verifyOneAuthIdentity } from '@/lib/oauth/oneauth';

export async function GET(request: NextRequest) {
  const origin = getOneAuthAppOrigin();
  if (!origin) return jsonError('OneAuth 登录尚未配置', 503);

  const params = request.nextUrl.searchParams;
  const login = consumeOneAuthLogin(params.get('state'), request.cookies.get(ONEAUTH_STATE_COOKIE)?.value);

  function finish(error?: string) {
    const url = new URL(error ? '/auth/callback' : (login?.returnTo ?? '/'), origin!);
    if (error) url.searchParams.set('oneauth_error', error);
    const response = NextResponse.redirect(url, 303);
    response.headers.set('Cache-Control', 'no-store');
    response.headers.set('Referrer-Policy', 'no-referrer');
    response.cookies.set(ONEAUTH_STATE_COOKIE, '', {
      path: ONEAUTH_CALLBACK_PATH, maxAge: 0, httpOnly: true, secure: true, sameSite: 'lax',
    });
    return response;
  }

  const token = params.get('token');
  if (!login || !token || params.getAll('state').length !== 1 || params.getAll('token').length !== 1) {
    return finish('invalid');
  }

  try {
    const email = await verifyOneAuthIdentity(token, login.callback);
    const adminClient = getAuthAdminClient();
    if (!adminClient) return finish('unavailable');

    // The marker is writable only by the Auth admin. Legacy email registration
    // auto-confirms, so its address alone cannot establish ownership of that account.
    const { error: createError } = await adminClient.auth.admin.createUser({
      email,
      email_confirm: true,
      app_metadata: { taibu_oneauth_email: email, taibu_oneauth_welcome_credits: true },
    });
    if (createError && createError.code !== 'email_exists' && createError.code !== 'user_already_exists') {
      return finish('unavailable');
    }

    const { data, error } = await adminClient.auth.admin.generateLink({ type: 'magiclink', email });
    if (error || !data.properties?.hashed_token) return finish('unavailable');
    if (data.user?.app_metadata.taibu_oneauth_email !== email) return finish('existing');

    const { data: verified, error: verifyError } = await createAnonClient().auth.verifyOtp({
      type: 'email',
      token_hash: data.properties.hashed_token,
    });
    if (verifyError || !verified.session || verified.user?.id !== data.user.id) return finish('unavailable');

    // Insert only on first login. If signup was interrupted, a retry can finish
    // creating the profile without topping up an existing balance.
    if (data.user.app_metadata.taibu_oneauth_welcome_credits === true) {
      const profile = await ensureUserRecordRow(adminClient, verified.user, 5);
      if (!profile.ok) return finish('unavailable');
    }

    const response = finish();
    setSessionCookies(response, verified.session);
    return response;
  } catch {
    return finish('unavailable');
  }
}
