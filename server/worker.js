// TrailPath plan sync. Private single-user API.
// Auth: Authorization: Bearer <SYNC_TOKEN> (Worker secret set by the account owner).
// Storage: one versioned JSON document in KV under key "state".
// Document: { version: int, updatedAt: ISO string, state: <plan payload> }
// PUT requires { baseVersion: int, state: {...} }; stale baseVersion -> 409 with current version.
const KEY = "state";
function json(body, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
}
function authorised(request, env) {
  if (!env.SYNC_TOKEN) return false;
  const h = request.headers.get("authorization") || "";
  const given = h.startsWith("Bearer ") ? h.slice(7) : "";
  // Constant-time-ish comparison.
  let diff = given.length ^ env.SYNC_TOKEN.length;
  for (let i = 0; i < Math.max(given.length, env.SYNC_TOKEN.length); i++) {
    diff |= (given.charCodeAt(i) || 0) ^ (env.SYNC_TOKEN.charCodeAt(i) || 0);
  }
  return diff === 0;
}
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/health") return json({ ok: true, service: "trailpath-sync" });
    if (url.pathname !== "/state") return json({ error: "not found" }, 404);
    if (!env.SYNC_TOKEN) return json({ error: "sync token not configured" }, 503);
    if (!authorised(request, env)) return json({ error: "unauthorised" }, 401);
    if (request.method === "GET") {
      const raw = await env.PLAN.get(KEY);
      if (!raw) return json({ version: 0, updatedAt: null, state: null });
      return new Response(raw, { headers: { "content-type": "application/json", "cache-control": "no-store" } });
    }
    if (request.method === "PUT") {
      let body;
      try { body = await request.json(); } catch { return json({ error: "invalid json" }, 400); }
      if (typeof body.baseVersion !== "number" || body.state === null || typeof body.state !== "object") {
        return json({ error: "expected {baseVersion:number, state:object}" }, 400);
      }
      const raw = await env.PLAN.get(KEY);
      const current = raw ? JSON.parse(raw) : { version: 0 };
      if (body.baseVersion !== current.version) {
        return json({ error: "version conflict", version: current.version, updatedAt: current.updatedAt ?? null }, 409);
      }
      const doc = { version: current.version + 1, updatedAt: new Date().toISOString(), state: body.state };
      await env.PLAN.put(KEY, JSON.stringify(doc));
      return json({ version: doc.version, updatedAt: doc.updatedAt });
    }
    return json({ error: "method not allowed" }, 405);
  }
};
