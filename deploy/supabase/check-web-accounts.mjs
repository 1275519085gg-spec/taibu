// Runs against an explicitly supplied Taibu URL; all temporary accounts are removed.
// node --env-file=.env deploy/supabase/check-web-accounts.mjs https://taibu.minapp.xin
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { createClient } from '@supabase/supabase-js';

const origin = process.argv[2];
assert.ok(origin, 'Pass the target Taibu URL explicitly');
const admin = createClient(process.env.SUPABASE_URL, process.env.SUPABASE_SECRET_KEY, {
  auth: { persistSession: false, autoRefreshToken: false },
});
const created = [];
const emails = [];
async function request(path, { body, cookie } = {}) {
  const res = await fetch(new URL(path, origin), {
    method: body ? 'POST' : 'GET',
    headers: { 'Content-Type': 'application/json', ...(cookie ? { Cookie: cookie } : {}) },
    body: body ? JSON.stringify(body) : undefined,
    signal: AbortSignal.timeout(15000),
  });
  const json = await res.json();
  return { res, json, cookie: res.headers.getSetCookie().map(s => s.split(';')[0]).join('; ') };
}
try {
  const accounts = [];
  for (let i = 0; i < 2; i++) {
    const email = `taibu-check-${Date.now()}-${i}@example.invalid`;
    emails.push(email);
    const password = `A1!${randomBytes(24).toString('hex')}`;
    const signup = await request('/api/auth', { body: { action: 'signUpAndSignIn', email, password, nickname: '验收账号' } });
    assert.equal(signup.res.status, 200, `signup failed: ${signup.json.error?.message}`);
    const id = signup.json.data.user.id;
    created.push(id);
    assert.ok(signup.cookie.includes('sb-access-token='), 'missing session cookie');
    const profile = await request('/api/user/profile', { cookie: signup.cookie });
    assert.equal(profile.res.status, 200, 'profile load failed');
    assert.equal(profile.json.profile.id, id);
    assert.equal(profile.json.profile.is_admin, false);
    const wrong = await request('/api/auth', { body: { action: 'signInWithPassword', email, password: 'DefinitelyWrong1!' } });
    assert.equal(wrong.res.status, 401, 'wrong password accepted');
    const login = await request('/api/auth', { body: { action: 'signInWithPassword', email, password } });
    assert.equal(login.res.status, 200, 'password login failed');
    const restored = await request('/api/auth', { cookie: login.cookie });
    assert.equal(restored.res.status, 200);
    assert.equal(restored.json.data.user.id, id);
    accounts.push({ id, cookie: login.cookie });
  }
  const note = await request('/api/notes', { cookie: accounts[0].cookie, body: { content: 'temporary private acceptance note' } });
  assert.equal(note.res.status, 200, 'private note creation failed');
  const notesA = await request('/api/notes', { cookie: accounts[0].cookie });
  const notesB = await request('/api/notes', { cookie: accounts[1].cookie });
  assert.equal(notesA.res.status, 200);
  assert.equal(notesB.res.status, 200);
  assert.equal(notesA.json.notes.length, 1);
  assert.equal(notesB.json.notes.length, 0, 'another account can see a private note');
  const models = await request('/api/models');
  assert.equal(models.res.status, 200, 'model catalog failed');
  const unauthorized = await request('/api/user/profile');
  assert.equal(unauthorized.res.status, 401);
  console.log('PASS: public HTTPS signup, password login/rejection, cookie session restore, profile, private notes isolation, model catalog and unauthenticated denial.');
} finally {
  for (const id of created) {
    for (const [table, column] of [['ming_notes', 'user_id'], ['user_settings', 'user_id'], ['users', 'id']]) {
      const { error } = await admin.from(table).delete().eq(column, id);
      if (error) throw new Error(`Temporary account cleanup (${table}): ${error.message}`);
    }
    const { error } = await admin.auth.admin.deleteUser(id);
    if (error) throw new Error(`Temporary auth cleanup: ${error.message}`);
  }
  if (emails.length) {
    const { error } = await admin.from('login_attempts').delete().in('email', emails);
    if (error) throw new Error(`Temporary login attempt cleanup: ${error.message}`);
  }
}
