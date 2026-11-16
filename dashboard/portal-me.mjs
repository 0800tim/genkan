// The child's own corner of the portal: signing in, and their own record.
//
// Two screens, and one rule that shapes both.
//
//   /signin   tap your name, type your PIN. Sets a signed cookie so the portal
//             knows who you are on a shared iPad, or on a device that is not
//             yours, or before a parent has assigned you one.
//   /me       your day, your week, your month. Your minutes, where they went,
//             what you earned. Nobody else's, ever.
//
// THE RULE: a PIN proves who is ASKING. It does not prove whose device this
// is. Earning still requires the device to belong to the child, exactly as it
// did before this file existed. Siblings learn each other's PINs within a
// week, and a PIN that could earn would be a PIN that could farm a brother's
// minutes onto your own account, or spend his. So a session unlocks READING
// your own record anywhere, and writing stays bound to the device. A household
// that wants it looser can set portal_settings.pin_may_earn (`genkan pin earn
// on`), and the default says no. docs/KIDS-PORTAL.md section 5 has the
// argument in full.
import { createHash, createHmac, randomBytes, timingSafeEqual } from "node:crypto";
// The same week, totals and pace the parent's dashboard uses for goals, so the
// child and the parent can never be shown two different answers.
import { weekBounds, weekTotals, goalProgress, fmt, GOAL_METRICS } from "./analytics.mjs";

// How many wrong PINs from one address before it stops answering, and for how
// long. Four digits is ten thousand combinations, which a bored child walks
// through in an evening; ten tries per fifteen minutes turns that evening into
// several years. Counted per ADDRESS, not per child, because the guesser picks
// which name to try and per-child counters would let them cycle siblings to
// keep every counter low.
const MAX_FAILS = 10;
const FAIL_WINDOW_MIN = 15;

export function createMe({ q, page, esc, demo = false }) {
  let secretCache = null;

  // The signing secret lives in the database so the host copy and the
  // container copy of the portal agree, and so a restart does not sign every
  // child out. Generated here rather than by a DEFAULT because a random
  // default would need pgcrypto and a predictable one is worse than none.
  async function secret() {
    if (secretCache) return secretCache;
    const [row] = await q("SELECT session_secret FROM portal_settings").catch(() => []);
    if (row?.session_secret) return (secretCache = row.session_secret);
    const s = randomBytes(32).toString("hex");
    // DO NOTHING, not DO UPDATE: two portal processes starting at once must
    // agree on one secret, and the loser of the race has to read the winner's
    // rather than overwrite it and sign out everybody the other just let in.
    await q("INSERT INTO portal_settings(only_row, session_secret) VALUES(true,$1) ON CONFLICT DO NOTHING", [s])
      .catch(() => {});
    const [again] = await q("SELECT session_secret FROM portal_settings").catch(() => []);
    return (secretCache = again?.session_secret || s);
  }

  const sign = (v, k) => createHmac("sha256", k).update(v).digest("hex").slice(0, 32);

  // childId.expiryMs.mac. The expiry is INSIDE the signed value, so a child
  // cannot extend their own session by editing the cookie: changing the expiry
  // changes what the signature has to be.
  async function makeCookie(childId, hours) {
    const k = await secret();
    const v = `${childId}.${Date.now() + hours * 3600_000}`;
    return `${v}.${sign(v, k)}`;
  }

  async function readCookie(raw) {
    if (!raw) return null;
    const m = /(?:^|;\s*)gk_kid=([^;]+)/.exec(raw);
    if (!m) return null;
    const parts = decodeURIComponent(m[1]).split(".");
    if (parts.length !== 3) return null;
    const [id, exp, mac] = parts;
    if (!/^\d{1,9}$/.test(id) || !/^\d{1,15}$/.test(exp)) return null;
    if (Number(exp) < Date.now()) return null;
    const want = sign(`${id}.${exp}`, await secret());
    // Constant time, because the comparison is against a value the caller
    // controls and a byte-at-a-time compare leaks where it stopped matching.
    const a = Buffer.from(mac), b = Buffer.from(want);
    if (a.length !== b.length || !timingSafeEqual(a, b)) return null;
    const [kid] = await q(
      "SELECT id,name,age,notes FROM children WHERE id=$1 AND active AND kind IN ('child','guest-child')", [Number(id)]);
    return kid || null;
  }

  const pinMatches = (given, stored) => {
    const [salt, want] = String(stored || "").split(":");
    if (!salt || !want) return false;
    const got = createHash("sha256").update(salt + ":" + given).digest("hex");
    const a = Buffer.from(got), b = Buffer.from(want);
    return a.length === b.length && timingSafeEqual(a, b);
  };

  async function tooManyFails(ip) {
    const [r] = await q(
      `SELECT count(*)::int n FROM portal_pin_attempts
        WHERE ip=$1 AND ts > now() - make_interval(mins => $2)`, [ip, FAIL_WINDOW_MIN]).catch(() => [{ n: 0 }]);
    return (r?.n || 0) >= MAX_FAILS;
  }

  // ---- the sign-in page ---------------------------------------------------
  // Names are listed rather than typed. A child picking their name off a list
  // is one tap; a child spelling it is a support call. The claim page
  // (portal.mjs) already lists them on the same network for the same reason,
  // so this leaks nothing that was not already on offer to a device sitting
  // on the island.
  async function signInPage(msg, preselect) {
    const kids = await q(`SELECT id, name, portal_pin IS NOT NULL AS has_pin FROM children
       WHERE kind IN ('child','guest-child') AND active ORDER BY name`);
    const withPin = kids.filter(k => k.has_pin);
    if (!withPin.length) {
      return page(`<div class="card">
        <h1>Signing in is not set up yet</h1>
        <div class="who">Nobody has a PIN yet, so the portal knows you by the device you
          are holding. A grown-up can give you a PIN with
          <code>genkan pin set &lt;your name&gt; &lt;pin&gt;</code>.</div>
        <p style="margin:14px 0 0"><a class="back" href="/">&larr; Back</a></p></div>`);
    }
    // A choice, not a submit button. Each name used to be its own submit
    // button, so a child who typed their PIN and pressed "Sign in" sent no
    // name at all, was told the PIN was wrong, and spent one of their ten
    // tries. Now either way of finishing the form sends both. The radio stays
    // visible: an older iPad cannot highlight a chosen label any other way.
    const only = withPin.length === 1 ? withPin[0].id : null;
    const btn = k => `<label class="opt pick"><input type="radio" name="child" value="${k.id}" required${
      (preselect === k.id || only === k.id) ? " checked" : ""}>${esc(k.name)}</label>`;
    return page(`<div class="card">
      <h1>Who are you?</h1>
      <div class="who">Tap your name and type your PIN. Then the portal knows it is you,
        whichever device you are on.</div>
      ${msg ? `<div class="msg">${esc(msg)}</div>` : ""}
      <form method="post" action="/signin">
        <div class="opts">${withPin.map(btn).join("")}</div>
        <label class="pin">Your PIN
          <input name="pin" type="password" inputmode="numeric" autocomplete="off"
                 maxlength="8" required placeholder="4 to 8 numbers"></label>
        <button class="go" type="submit">Sign in</button>
      </form>
      <p style="margin:14px 0 0"><a class="back" href="/">&larr; Back</a></p></div>`);
  }

  // One sign-in at a time per address. The lockout reads the count of wrong
  // PINs and the wrong PIN is written afterwards, so guesses sent in parallel
  // all read the same low count: test/portal-test.sh got 14 of 30 checked
  // against a limit of 10 before this. A queue per address closes that gap
  // without slowing anyone else down. The portal is one process, so an
  // in-memory queue is enough; the entry goes when the queue is empty.
  const signInQueue = new Map();   // ip -> the last sign-in queued from it
  async function doSignIn(ip, form) {
    const prev = signInQueue.get(ip) || Promise.resolve();
    let release;
    const mine = new Promise(r => { release = r; });
    const tail = prev.then(() => mine);
    signInQueue.set(ip, tail);
    await prev;
    try { return await signInOnce(ip, form); }
    finally { release(); if (signInQueue.get(ip) === tail) signInQueue.delete(ip); }
  }

  async function signInOnce(ip, form) {
    if (await tooManyFails(ip))
      return { html: await signInPage("Too many wrong PINs. Wait a few minutes, or ask a grown-up.") };
    const id = Number(form.get("child") || 0);
    const pin = String(form.get("pin") || "");
    const [kid] = await q(
      "SELECT id,name,portal_pin FROM children WHERE id=$1 AND active AND kind IN ('child','guest-child')", [id]);
    // One message for "no such child", "no PIN set" and "wrong PIN". Telling a
    // guesser which of the three they hit is telling them how to guess better.
    if (!kid || !kid.portal_pin || !pinMatches(pin, kid.portal_pin)) {
      await q("INSERT INTO portal_pin_attempts(ip, child) VALUES($1,$2)", [ip, kid?.name || null]).catch(() => {});
      return { html: await signInPage("That PIN is not right. Try again, or ask a grown-up.", id) };
    }
    const [set] = await q("SELECT session_hours FROM portal_settings").catch(() => []);
    const hours = set?.session_hours || 12;
    return {
      redirect: "/me",
      // No Secure flag: the island serves plain HTTP today and a Secure cookie
      // would simply never be sent (docs/KIDS-PORTAL.md section 4). Add it the
      // day TLS lands, and not before, or sign-in silently stops working.
      cookie: `gk_kid=${encodeURIComponent(await makeCookie(kid.id, hours))}; Path=/; Max-Age=${hours * 3600}; HttpOnly; SameSite=Lax`,
    };
  }

  const signOutCookie = "gk_kid=; Path=/; Max-Age=0; HttpOnly; SameSite=Lax";

  // ---- the child's own record ---------------------------------------------
  // Everything here is the child's own data, which the privacy charter (P11)
  // already promises them. Two rules, both borrowed from the house board
  // (docs/GAMIFICATION.md): it is their data and not a scoreboard, so no
  // sibling appears anywhere on it; and it explains rather than scolds.
  const CATS = [
    { id: "gaming", label: "Gaming", colour: "#f472b6" },
    { id: "video",  label: "Video",  colour: "#60a5fa" },
    { id: "social", label: "Social", colour: "#fbbf24" },
  ];

  async function meData(childId) {
    const rows = await q(
      `SELECT day::text AS day, category, used_min, budget_min, bonus_min, total_used_min
         FROM child_day_usage WHERE child_id=$1 ORDER BY day`, [childId]);
    const earned = await q(
      `SELECT ts::date::text AS day, kind, minutes, reason FROM time_events
        WHERE child_id=$1 AND ts > now() - interval '28 days' ORDER BY ts DESC`, [childId]).catch(() => []);
    const [rem] = await q("SELECT * FROM time_remaining WHERE child_id=$1", [childId]).catch(() => []);
    return { rows, earned, rem };
  }

  // A stacked bar per day. Hand-drawn SVG rather than a chart library: the
  // portal ships no JavaScript to the child at all, and a page that works with
  // scripting off is a page that works on a locked-down school device.
  function weekChart(days, byDay) {
    const W = 320, H = 120, pad = 18, bw = Math.floor((W - pad) / days.length) - 6;
    const max = Math.max(30, ...days.map(d => CATS.reduce((s, c) => s + (byDay[d]?.[c.id] || 0), 0)));
    const bars = days.map((d, i) => {
      const x = pad + i * (bw + 6);
      let y = H - 16;
      const segs = CATS.map(c => {
        const v = byDay[d]?.[c.id] || 0;
        if (!v) return "";
        const h = Math.max(1, Math.round((v / max) * (H - 34)));
        y -= h;
        return `<rect x="${x}" y="${y}" width="${bw}" height="${h}" fill="${c.colour}" rx="2"><title>${
          esc(new Date(d + "T00:00").toLocaleDateString("en-NZ", { weekday: "long" }))}: ${v} min ${c.label.toLowerCase()}</title></rect>`;
      }).join("");
      const lbl = new Date(d + "T00:00").toLocaleDateString("en-NZ", { weekday: "narrow" });
      return `${segs}<text x="${x + bw / 2}" y="${H - 3}" text-anchor="middle"
        font-size="10" fill="#ddd6fe">${esc(lbl)}</text>`;
    }).join("");
    return `<svg viewBox="0 0 ${W} ${H}" width="100%" height="${H}" role="img"
      aria-label="Minutes per day for the last week">${bars}
      <line x1="${pad - 4}" y1="${H - 16}" x2="${W}" y2="${H - 16}" stroke="#7c3aed" stroke-width="1"/>
      <text x="0" y="14" font-size="10" fill="#ddd6fe">${max} min</text></svg>`;
  }

  // This week's goals, worked out exactly as the dashboard's child page does
  // (analytics.mjs). Caught, because a box whose database has no goals table
  // yet must still show a child their record.
  async function myGoals(childId) {
    try {
      const goals = await q(`SELECT id, metric, direction, target_min FROM goals
                              WHERE child_id=$1 AND active ORDER BY id`, [childId]);
      if (!goals.length) return [];
      const w = await weekBounds(q, null);
      const t = (await weekTotals(q, w.start, w.end)).get(childId) || {};
      return goals.map(g => goalProgress(g, t, w.elapsed));
    } catch { return []; }
  }

  // A goal as a child reads it. The words are the dashboard's (goalProgress),
  // the picture is simpler: one bar, one line where the goal is.
  const goalRow = g => {
    const scale = Math.max(g.used, g.target, 1);
    const fill = Math.min(100, (g.used / scale) * 100), mark = Math.min(100, (g.target / scale) * 100);
    const aim = g.direction === "at_least" ? `at least ${fmt.min(g.target)}` : `no more than ${fmt.min(g.target)}`;
    return `<div class="mgoal ${esc(g.state)}">
      <div class="mghead"><span>${esc(g.metric.label)}: ${esc(aim)} a week</span><b>${esc(fmt.min(g.used))}</b></div>
      <div class="mgtrack" role="img" aria-label="${esc(g.metric.label)}: ${esc(fmt.min(g.used))} so far, goal ${esc(aim)}. ${esc(g.headline)}.">
        <span class="mgfill" style="width:${fill.toFixed(1)}%"></span><span class="mgmark" style="left:${mark.toFixed(1)}%"></span></div>
      <div class="mgfoot">${esc(g.headline)}</div></div>`;
  };

  // A goal the child suggests (goal_proposals, schema-goals.sql). Asking
  // grants nothing: the suggestion waits for a parent on the dashboard, like
  // a chore claim. The portal's POST gate has already required the device to
  // be this child's (or a household that lets a PIN earn), and the database
  // holds the three-a-day cap and the one-waiting-per-goal rule, so this only
  // checks the words and says which rule said no.
  const PROPOSE_MAX_DAY = 3;
  async function propose(childId, form, via) {
    const metric = String(form.get("metric") || ""), direction = String(form.get("direction") || "");
    const hours = Number(form.get("hours"));
    // The child's own words: kept short, control characters out. Shown with
    // esc() on /me and on the parent's Home page, never as markup.
    const note = String(form.get("note") || "").replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, 200);
    const minutes = Math.round(hours * 60);
    if (!Object.prototype.hasOwnProperty.call(GOAL_METRICS, metric) || !["at_most", "at_least"].includes(direction)
        || !Number.isFinite(hours) || minutes < 1 || minutes > 10080) return "bad";
    try {
      await q(`INSERT INTO goal_proposals(child_id, metric, direction, target_min, note, via)
               VALUES($1,$2,$3,$4,$5,$6)`, [childId, metric, direction, minutes, note || null, via === "pin" ? "pin" : "device"]);
      return "sent";
    } catch (e) {
      if (e.code === "23505") return "waiting";
      if (/goal_proposals_cap/.test(e.message || "")) return "full";
      return "bad";
    }
  }
  // The last fortnight of this child's suggestions, newest first, and how many
  // today. Caught: a database without the table still shows the record.
  async function myProposals(childId) {
    try {
      return await q(`SELECT metric, direction, target_min, note, status, (ts >= date_trunc('day', now())) AS today
                        FROM goal_proposals WHERE child_id=$1 AND ts > now() - interval '14 days'
                       ORDER BY ts DESC LIMIT 10`, [childId]);
    } catch { return null; }
  }
  const SAID = {
    sent: "Sent. Dad will see it on his screen, and it becomes a goal if he says yes.",
    waiting: "You already have that one waiting for Dad.",
    full: "That is three suggestions today, which is the most. Try again tomorrow.",
    bad: "That did not work. Pick a goal and a number of hours, then try again.",
  };

  async function mePage(kid, viaPin, said = "") {
    const [{ rows, earned, rem }, goals, props] = await Promise.all([meData(kid.id), myGoals(kid.id), myProposals(kid.id)]);
    const byDay = {};
    let today = null;
    for (const r of rows) {
      (byDay[r.day] ||= {})[r.category] = r.used_min;
      byDay[r.day].total = r.total_used_min;
      byDay[r.day].budget = r.budget_min + r.bonus_min;
    }
    const allDays = Object.keys(byDay).sort();
    const week = allDays.slice(-7);
    today = byDay[allDays[allDays.length - 1]] || {};

    const used = rem?.used_min ?? today.total ?? 0;
    const cap = (rem?.budget_min ?? 0) + (rem?.bonus_min ?? 0);
    const left = rem?.remaining_min ?? Math.max(0, cap - used);
    const pct = cap > 0 ? Math.min(100, Math.round((used / cap) * 100)) : 0;

    const catRow = c => {
      const v = today[c.id] || 0;
      const wk = week.reduce((s, d) => s + (byDay[d]?.[c.id] || 0), 0);
      return `<tr><td><span class="dot" style="background:${c.colour}"></span>${c.label}</td>
        <td class="num">${v} min</td><td class="num dim">${wk} min</td></tr>`;
    };

    const quizMin = earned.filter(e => e.kind === "earn" && String(e.reason || "").startsWith("quiz:"))
                          .reduce((s, e) => s + Number(e.minutes || 0), 0);
    const jobMin = earned.filter(e => e.kind === "earn" && !String(e.reason || "").startsWith("quiz:"))
                         .reduce((s, e) => s + Number(e.minutes || 0), 0);

    return page(`<div class="card">
      <h1>Hi ${esc(kid.name)}</h1>
      <div class="who">Your own record. Nobody else's, and nobody is being compared.</div>

      <h2 class="sec">Today</h2>
      ${cap > 0 ? `<div class="bar"><span style="width:${pct}%"></span></div>
        <p class="lede"><strong>${used}</strong> of your <strong>${cap}</strong> minutes used.
        <strong>${left}</strong> left.</p>`
      : `<p class="lede">You have no daily limit set today.</p>`}

      <h2 class="sec">Where your time went</h2>
      <table class="usage"><thead><tr><th></th><th class="num">Today</th><th class="num">This week</th></tr></thead>
        <tbody>${CATS.map(catRow).join("")}</tbody></table>
      <p class="foot">These are counted separately from the minutes above, so they will not
        add up to the same number. Music, schoolwork and messaging are never counted at all,
        and downloads are measured but never charged.</p>

      <h2 class="sec">Your week</h2>
      ${weekChart(week, byDay)}

      ${goals.length ? `<h2 class="sec">Your goals this week</h2>
      ${goals.map(goalRow).join("")}
      <p class="foot">A goal is something to talk about at the end of the week, not a limit.
        Nothing here ever switches anything off. Day ${goals[0].elapsed} of 7.</p>` : ""}

      ${props === null ? "" : suggestBlock(kid, props, said)}

      <h2 class="sec">What you earned</h2>
      <p class="lede">In the last four weeks you earned <strong>${quizMin}</strong> minutes from
        quizzes${jobMin ? ` and <strong>${jobMin}</strong> from jobs` : ""}.</p>
      <p class="foot">You can do a quiz any time, not only when you have run out.
        Minutes you earn now are yours to spend later.</p>

      <div class="opts" style="margin-top:18px">
        <a class="opt" href="/learn">Learning</a>
        <a class="opt" href="/">Quizzes and jobs</a>
      </div>
      ${viaPin ? `<form method="post" action="/signout" style="margin-top:14px">
        <button class="back" type="submit">Sign out</button></form>` : ""}
    </div>`);
  }

  // Suggest a goal, and what came of the last few. Only on a page where the
  // child may write (their own device, or a household that lets a PIN earn).
  function suggestBlock(kid, props, said) {
    const aim = (d, m) => `${d === "at_least" ? "at least" : "no more than"} ${fmt.min(m)} a week`;
    const word = { pending: "waiting for Dad", approved: "Dad said yes", declined: "not this time" };
    const list = props.length ? `<ul class="gplist">${props.map(p => `<li><span>${esc((GOAL_METRICS[p.metric] || { label: p.metric }).label)}:
        ${esc(aim(p.direction, p.target_min))}${p.note ? ` <q>${esc(p.note)}</q>` : ""}</span>
        <b class="gp-${esc(p.status)}">${esc(word[p.status] || p.status)}</b></li>`).join("")}</ul>` : "";
    const today = props.filter(p => p.today).length;
    const msg = SAID[said] ? `<p class="lede" role="status">${esc(SAID[said])}</p>` : "";
    const form = !kid.real
      ? `<p class="foot">You can suggest a goal from your own device.</p>`
      : today >= PROPOSE_MAX_DAY
      ? `<p class="foot">That is three suggestions today. Try again tomorrow.</p>`
      : `<form class="gpform" method="post" action="/goal-propose">
          <label class="gpl">I would like
            <select name="direction"><option value="at_most">no more than</option><option value="at_least">at least</option></select></label>
          <label class="gpl"><input name="hours" type="number" min="0.25" max="60" step="0.25" required inputmode="decimal"
            aria-label="Hours a week"> hours a week of</label>
          <label class="gpl"><select name="metric" aria-label="What the goal is about">${Object.entries(GOAL_METRICS)
            .map(([k, m]) => `<option value="${esc(k)}">${esc(m.label.toLowerCase())}</option>`).join("")}</select></label>
          <label class="gpl gpwhy">Why? (you can leave this empty)
            <textarea name="note" maxlength="200" rows="2"></textarea></label>
          <button class="opt" type="submit">Ask Dad</button>
        </form>`;
    return `<h2 class="sec">Suggest a goal</h2>
      <p class="foot">A goal you pick yourself. Nothing changes until Dad says yes, and a goal never switches anything off.</p>
      ${msg}${form}${list}`;
  }

  return { readCookie, signInPage, doSignIn, signOutCookie, mePage, propose };
}

export const ME_CSS = `
.sec{font-size:15px;margin:22px 0 8px;opacity:.85;letter-spacing:.02em;text-transform:uppercase}
.bar{height:12px;border-radius:6px;background:rgba(255,255,255,.15);overflow:hidden}
.bar span{display:block;height:100%;background:linear-gradient(90deg,#a78bfa,#f472b6)}
.lede{margin:10px 0 0;font-size:16px}
/* The name buttons on the sign-in and claim pages, and the links at the foot
   of /me. These classes were used from 2026-09-09 and never styled, so they
   rendered as browser-default buttons and links run together. */
.opts{display:flex;flex-wrap:wrap;gap:8px;margin:12px 0}
.opt{flex:1 1 auto;min-width:96px;background:rgba(255,255,255,.12);color:inherit;border:1px solid rgba(255,255,255,.25);
  border-radius:10px;padding:12px 14px;font:inherit;font-weight:600;text-align:center;text-decoration:none;cursor:pointer}
.opt:hover,.opt:focus-visible{background:rgba(255,255,255,.22)}
.pick input{margin:0 8px 0 0;accent-color:#a78bfa;vertical-align:-2px}
.pick:has(input:checked){background:rgba(167,139,250,.45);border-color:#c4b5fd}
.pick:focus-within{outline:2px solid #c4b5fd;outline-offset:2px}
.mgoal{margin:10px 0 0}
.mghead{display:flex;justify-content:space-between;gap:10px;font-size:15px}
.mghead b{white-space:nowrap}
.mgtrack{position:relative;height:10px;border-radius:5px;background:rgba(255,255,255,.15);margin-top:5px}
.mgfill{position:absolute;left:0;top:0;bottom:0;border-radius:5px;background:linear-gradient(90deg,#a78bfa,#f472b6)}
.mgmark{position:absolute;top:-3px;bottom:-3px;width:2px;margin-left:-1px;background:#fde68a}
.mgfoot{font-size:13px;opacity:.75;margin-top:3px}
.mgoal.over .mgfill{background:#f59e0b}
.foot{margin:8px 0 0;font-size:13px;opacity:.7;line-height:1.5}
.gpform{display:flex;flex-wrap:wrap;gap:8px;align-items:center;margin:10px 0 0}
.gpl{display:flex;flex-wrap:wrap;gap:8px;align-items:center;font-size:15px}
.gpform select,.gpform input,.gpform textarea{min-height:44px;font:inherit;font-size:16px;border-radius:10px;
  border:1px solid rgba(255,255,255,.3);background:rgba(0,0,0,.25);color:inherit;padding:8px 10px}
.gpform input{width:5.5em}
.gpwhy{flex:1 1 100%;flex-direction:column;align-items:stretch}
.gpwhy textarea{width:100%;box-sizing:border-box;resize:vertical}
.gplist{list-style:none;margin:12px 0 0;padding:0}
.gplist li{display:flex;justify-content:space-between;gap:10px;padding:7px 0;border-top:1px solid rgba(255,255,255,.12);font-size:15px}
.gplist b{white-space:nowrap;font-weight:600}
.gp-approved{color:#86efac}.gp-declined{opacity:.75}
table.usage{width:100%;border-collapse:collapse;margin-top:6px}
table.usage th{font-size:13px;text-align:left;opacity:.8;font-weight:600;padding:0 0 4px}
table.usage td{padding:7px 0;border-top:1px solid rgba(255,255,255,.12);font-size:15px}
table.usage .num{text-align:right;font-variant-numeric:tabular-nums}
table.usage .dim{opacity:.75}
.dot{display:inline-block;width:10px;height:10px;border-radius:3px;margin-right:8px;vertical-align:middle}
`;
