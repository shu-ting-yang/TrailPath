# TrailPath cloud plan sync (server)

Private single-user sync API running in the owner's own Cloudflare account (free tier).

- Worker: `trailpath-sync` — https://trailpath-sync.trailpath-shuting.workers.dev
- KV namespace: `trailpath-plan` (binding `PLAN`), one key `state`
- Endpoints: `GET /health` (public, no data), `GET /state`, `PUT /state`
- Auth: `Authorization: Bearer <SYNC_TOKEN>`; unauthenticated requests get 401,
  and until the secret is set the API returns 503 and serves nothing.
- Document: `{version, updatedAt, state}`. `PUT` requires `{baseVersion, state}`;
  a stale `baseVersion` gets `409` with the current version (optimistic concurrency).
- Only plan fields sync (races, pauses, edits, baseline, recovery preferences).
  Health activities, period starts and calendar bookkeeping stay on the phone.

## One-time setup (owner)

1. In Cloudflare dashboard: Workers & Pages → `trailpath-sync` → Settings →
   Variables and Secrets → add secret `SYNC_TOKEN` with a long random value
   you invent (e.g. from a password manager). Only you know it.
2. In TrailPath on iPhone: Settings → Cloud plan sync → enter the same token,
   Save token, then Sync now. First sync uploads the phone's existing plan.
3. To rotate: change the secret in Cloudflare and re-enter it in the app.

## Redeploy

`worker.js` is the deployed source. Redeploy with Wrangler or the Cloudflare API,
keeping the `PLAN` KV binding and the `SYNC_TOKEN` secret.
