// A budget of POSTs per visitor, for the PUBLIC DEMO only. Used by both demo
// servers: the dashboard (server.mjs) and the kids' portal (portal.mjs).
//
// THE PUBLIC DEMO TAKES WRITES FROM ANYBODY, on purpose: a visitor should be
// able to approve a job, pass a quiz or claim a chore and see it land. It is
// reset nightly, but nothing limited how much one visitor could write in a
// day, and its database shares a disk with other sites (security review
// 2026-10, open item 3). So in demo mode, and ONLY in demo mode, each visitor
// gets a budget of POSTs per window, and the whole server gets a ceiling as
// well, because a visitor who can change their address can have any number of
// budgets.
//
// Who a visitor is: the demo sits behind a Cloudflare tunnel to 127.0.0.1, so
// every request arrives from the tunnel's address and the visitor's own is in
// cf-connecting-ip, which Cloudflare sets and overwrites. At home there is no
// Cloudflare and that header is whatever the sender typed, so a caller makes
// a limiter only when GENKAN_DEMO=1, and nothing here runs at home at all.
//
// Each server has its own budget (they are two processes), with the same
// numbers: DEMO_POST_MAX per visitor, DEMO_POST_ALL for everyone, per
// DEMO_POST_WINDOW_S.
export function demoPostLimiter(env = process.env) {
  const max = Number(env.DEMO_POST_MAX || 120);
  const all = Number(env.DEMO_POST_ALL || 3000);
  const windowMs = Number(env.DEMO_POST_WINDOW_S || 3600) * 1000;
  const s = { start: 0, all: 0, by: new Map() };
  function allowed(req) {
    const now = Date.now();
    if (now - s.start > windowMs) { s.start = now; s.all = 0; s.by.clear(); }
    const raw = String(req.headers["cf-connecting-ip"] || "");
    const who = /^[0-9a-fA-F.:]{2,45}$/.test(raw) ? raw : (req.socket.remoteAddress || "?");
    const n = (s.by.get(who) || 0) + 1;
    if (n > max || s.all + 1 > all) return false;
    // Bounded memory too: an address-rotating visitor cannot grow the map past
    // the ceiling, because every entry is at least one counted POST.
    s.by.set(who, n); s.all += 1;
    return true;
  }
  return { allowed, retryAfterS: Math.ceil(windowMs / 1000) };
}
