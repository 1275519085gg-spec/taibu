import { createPublicKey, randomBytes, verify } from 'node:crypto';

const ONEAUTH_ISSUER = 'https://oneauth.minapp.xin';
const PUBLIC_KEY_TTL_MS = 5 * 60 * 1000;
const TOKEN_MAX_AGE_SECONDS = 60;

let cachedPublicKey: ReturnType<typeof createPublicKey> | null = null;
let cachedPublicKeyExpiresAt = 0;

export const ONEAUTH_STATE_COOKIE = 'taibu-oneauth-state';
export const ONEAUTH_CALLBACK_PATH = '/api/auth/oneauth/callback';
export const ONEAUTH_STATE_TTL = 600;

type PendingLogin = { callback: string; returnTo: string; expiresAt: number };
const runtime = globalThis as typeof globalThis & { taibuOneAuthLogins?: Map<string, PendingLogin> };
const pendingLogins = runtime.taibuOneAuthLogins ??= new Map<string, PendingLogin>();

export function getOneAuthAppOrigin(): string | null {
  const value = process.env.ONEAUTH_APP_ORIGIN;
  if (!value) return null;
  const url = new URL(value);
  return url.protocol === 'https:' && url.origin === value ? value : null;
}

export function beginOneAuthLogin(origin: string, returnTo: string | null = null) {
  const now = Date.now();
  for (const [state, login] of pendingLogins) {
    if (login.expiresAt <= now) pendingLogins.delete(state);
  }
  if (pendingLogins.size >= 5000) return null;

  const state = randomBytes(32).toString('hex');
  const callback = new URL(ONEAUTH_CALLBACK_PATH, origin);
  callback.searchParams.set('state', state);
  const destination = returnTo && /^\/(?![\/\\])/.test(returnTo) && !/[\x00-\x1f\x7f]/.test(returnTo) && returnTo.length <= 2048
    ? new URL(returnTo, origin)
    : null;
  const sameOrigin = destination?.origin === origin;
  pendingLogins.set(state, {
    callback: callback.href,
    returnTo: sameOrigin && destination ? destination.href : origin,
    expiresAt: now + ONEAUTH_STATE_TTL * 1000,
  });

  const login = new URL('/login', ONEAUTH_ISSUER);
  login.searchParams.set('return_to', callback.href);
  return { state, location: login.href };
}

export function consumeOneAuthLogin(state: string | null, cookie: string | undefined): PendingLogin | null {
  if (!state || cookie !== state) return null;
  const login = pendingLogins.get(state);
  pendingLogins.delete(state);
  return login && login.expiresAt > Date.now() ? login : null;
}

async function getOneAuthPublicKey(): Promise<ReturnType<typeof createPublicKey>> {
  if (cachedPublicKey && cachedPublicKeyExpiresAt > Date.now()) {
    return cachedPublicKey;
  }

  const response = await fetch(`${ONEAUTH_ISSUER}/public-key.pem`, {
    signal: AbortSignal.timeout(5000),
    redirect: 'error',
    cache: 'no-store',
    headers: { accept: 'text/plain' },
  });
  if (!response.ok) {
    throw new Error(`OneAuth public key request failed with ${response.status}`);
  }

  const publicKey = createPublicKey(await response.text());
  if (publicKey.asymmetricKeyType !== 'ed25519') {
    throw new Error('OneAuth returned an unsupported public key');
  }

  cachedPublicKey = publicKey;
  cachedPublicKeyExpiresAt = Date.now() + PUBLIC_KEY_TTL_MS;
  return publicKey;
}

function decodePart(value: string): Record<string, unknown> {
  const decoded = JSON.parse(Buffer.from(value, 'base64url').toString('utf8')) as unknown;
  if (!decoded || typeof decoded !== 'object' || Array.isArray(decoded)) {
    throw new Error('Invalid OneAuth token payload');
  }
  return decoded as Record<string, unknown>;
}

function isValidEmail(value: unknown): value is string {
  return typeof value === 'string'
    && value.length <= 254
    && /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value)
    && value === value.toLowerCase();
}

export async function verifyOneAuthIdentity(token: string, callback: string): Promise<string> {
  if (token.length > 8192) throw new Error('Invalid OneAuth token');
  const parts = token.split('.');
  if (parts.length !== 3 || parts.some((part) => !/^[A-Za-z0-9_-]+$/.test(part))) {
    throw new Error('Invalid OneAuth token');
  }

  const [encodedHeader, encodedClaims, encodedSignature] = parts;
  const header = decodePart(encodedHeader);
  const claims = decodePart(encodedClaims);
  const publicKey = await getOneAuthPublicKey();
  const signature = Buffer.from(encodedSignature, 'base64url');

  if (
    header.alg !== 'EdDSA'
    || header.typ !== 'JWT'
    || !verify(null, Buffer.from(`${encodedHeader}.${encodedClaims}`), publicKey, signature)
  ) {
    throw new Error('Invalid OneAuth token signature');
  }

  const now = Math.floor(Date.now() / 1000);
  if (
    claims.iss !== ONEAUTH_ISSUER
    || claims.aud !== callback
    || !Number.isSafeInteger(claims.iat)
    || !Number.isSafeInteger(claims.exp)
    || (claims.iat as number) > now + 5
    || (claims.exp as number) <= now
    || (claims.exp as number) <= (claims.iat as number)
    || (claims.exp as number) - (claims.iat as number) > TOKEN_MAX_AGE_SECONDS
    || !isValidEmail(claims.email)
  ) {
    throw new Error('Invalid OneAuth token claims');
  }

  return claims.email;
}
