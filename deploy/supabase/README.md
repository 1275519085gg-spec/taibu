# Taibu's private Supabase runtime

This is a minimal self-hosted Supabase backend for the Taibu web service. It
runs its PostgreSQL database, Auth and PostgREST API in Docker; nginx exposes
them only on `127.0.0.1:3385`. Public TLS remains on the existing Taibu site.
Postgres and GoTrue are not published on host ports.

The server runtime lives at `/data/taibu-supabase`; its `.env` and
`app-credentials.json` are generated with mode `0600` and are not committed.
The web service reads its private `/data/taibu/.env` through the
`taibu-secrets` system group. The only app-specific public configuration is a
loopback Supabase URL and publishable/anonymous key. The Auth admin key and
dedicated system-admin password stay server-side.

Bootstrap imports `supabase/init_schema.sql`, the eight RPC bundles in
`supabase/manual/20261025_apply_missing_rpcs.sql`, and the dated migrations in
`supabase/migrations/20261224_*.sql`. Apply those migrations in order. They
reuse the Taibu tables, establish owner/admin row policies and Auth profile
creation, protect credits/admin fields, retain anonymous read access only to
public configuration, provide bounded login-attempt accounting and limit
public account creation to ten per IP each day.

For the AI analysis workflow, also apply `20260506_create_analysis_conversation_with_history.sql`
and `20261226_0100_restore_analysis_credit_rpcs.sql` after the account permissions
migration. Apply `20261226_0200_add_codex_responses_gateway.sql` to provision the
Codex model and configure `CODEX_API_KEY` in the private Web environment.

Email signup currently auto-confirms. SMTP and OAuth providers, including
WeChat, are not configured. Enable them only after supplying provider
credentials and a delivery configuration.

From `/data/taibu`, the permission check is:

```sh
docker compose --project-directory /data/taibu-supabase exec -T db \
  psql -U postgres -d taibu -q < deploy/supabase/check-account-permissions.sql
```

The public web flow can be checked with the temporary-account script:

```sh
node --env-file=.env deploy/supabase/check-web-accounts.mjs https://taibu.minapp.xin
```

It deletes its test accounts in `finally`. Never pass a real user address or
use test accounts with non-test data.


## OneAuth

Set `ONEAUTH_APP_ORIGIN` to the public HTTPS origin without a trailing slash.
OneAuth returns to `/api/auth/oneauth/callback`. Disable proxy access logging
and request URL capture for that exact path because OneAuth sends its short-lived
identity assertion in the query string. Keep the start and callback on the same
Web instance. Restarting the instance expires pending logins.

OneAuth creates new Taibu accounts backed by Supabase Auth. Existing email
accounts keep their original login. They are not linked automatically, since
the self-hosted email registration flow can auto-confirm an address.
