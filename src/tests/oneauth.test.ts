import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import test from 'node:test';
import { beginOneAuthLogin, consumeOneAuthLogin, verifyOneAuthIdentity } from '../lib/oauth/oneauth';

const origin = 'https://taibu.example';
const issuer = 'https://oneauth.minapp.xin';

test('OneAuth binds the callback to the original browser and consumes the state once', () => {
  const login = beginOneAuthLogin(origin, '/bazi/result?tab=analysis#result');
  assert.ok(login);
  const callback = new URL(login.location).searchParams.get('return_to');

  assert.equal(consumeOneAuthLogin(login.state, 'wrong cookie'), null);
  const pending = consumeOneAuthLogin(login.state, login.state);
  assert.equal(pending?.callback, callback);
  assert.equal(pending?.returnTo, origin + '/bazi/result?tab=analysis#result');
  assert.equal(consumeOneAuthLogin(login.state, login.state), null);
});

test('OneAuth returns to the local homepage for external targets', () => {
  for (const path of ['//external.example', '/\\external.example', 'https://external.example']) {
    const login = beginOneAuthLogin(origin, path);
    assert.ok(login);
    assert.equal(consumeOneAuthLogin(login.state, login.state)?.returnTo, origin);
  }
});

test('OneAuth verifies the issuer key, callback audience and short token lifetime', async (t) => {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  t.mock.method(globalThis, 'fetch', async () => new Response(
    publicKey.export({ type: 'spki', format: 'pem' }).toString(),
  ));

  const callback = origin + '/api/auth/oneauth/callback?state=example';
  const now = Math.floor(Date.now() / 1000);
  const email = 'reader@example.com';
  const header = Buffer.from(JSON.stringify({ alg: 'EdDSA', typ: 'JWT' })).toString('base64url');
  function token(exp: number) {
    const payload = Buffer.from(JSON.stringify({ iss: issuer, aud: callback, email, iat: now, exp })).toString('base64url');
    const body = header + '.' + payload;
    return body + '.' + sign(null, Buffer.from(body), privateKey).toString('base64url');
  }

  assert.equal(await verifyOneAuthIdentity(token(now + 60), callback), email);
  await assert.rejects(verifyOneAuthIdentity(token(now + 60), callback + 'wrong'));
  await assert.rejects(verifyOneAuthIdentity(token(now), callback));
  await assert.rejects(verifyOneAuthIdentity(token(now + 61), callback));
});
