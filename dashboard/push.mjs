// The dashboard as an app on a parent's phone, and Genkan's alerts as that
// phone's own notifications (Tim, 2026-11-17). docs/NOTIFICATIONS.md, "On the
// phone itself".
//
//   /manifest.webmanifest   what makes "Add to home screen" an app
//   /sw.js                  the service worker: shows a pushed alert, opens
//                           the dashboard when it is tapped
//   /icons/genkan-*.png     the app's icon
//   POST /api/push          subscribe or unsubscribe this phone
//
// A phone subscribes from the Notifications page; that adds a row to
// push_subscriptions and a notify route of kind 'webpush' pointing at it, so
// every rule a route has (severity, categories, quiet hours, never twice, the
// rate) applies, and bin/genkan-notify sends it through dashboard/webpush.mjs.
// Only works over the dashboard's https address: a browser offers push only
// to a secure page.
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { endpointOk, keysOk } from "./webpush.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const DEMO = process.env.GENKAN_DEMO === "1";
const VAPID_PUBLIC = process.env.GENKAN_VAPID_PUBLIC || "";
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const ICONS = Object.fromEntries(["192", "512"].map(s => {
  try { return [s, readFileSync(join(HERE, "icons", `genkan-${s}.png`))]; } catch { return [s, null]; }
}));

export const MANIFEST = JSON.stringify({
  name: "Genkan", short_name: "Genkan", description: "The family router",
  start_url: "/", scope: "/", display: "standalone", orientation: "any",
  background_color: "#14161f", theme_color: "#14161f",
  icons: [
    { src: "/icons/genkan-192.png", sizes: "192x192", type: "image/png", purpose: "any maskable" },
    { src: "/icons/genkan-512.png", sizes: "512x512", type: "image/png", purpose: "any maskable" },
  ],
});

// The service worker. Small on purpose: it caches nothing (a stale Genkan
// page is worse than none), it shows what genkan-notify pushed, and a tap
// opens the dashboard (or the page the alert names).
export const SW = `self.addEventListener('install', e => self.skipWaiting());
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('push', e => {
  let d = {};
  try { d = e.data ? e.data.json() : {}; } catch (x) { d = { body: e.data ? e.data.text() : '' }; }
  e.waitUntil(self.registration.showNotification(d.title || 'Genkan', {
    body: d.body || '', tag: d.tag || 'genkan', renotify: true,
    icon: '/icons/genkan-192.png', badge: '/icons/genkan-192.png',
    requireInteraction: d.severity === 'urgent', data: { url: d.url || '/' } }));
});
self.addEventListener('notificationclick', e => {
  e.notification.close();
  const url = (e.notification.data && e.notification.data.url) || '/';
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(list => {
    for (const c of list) { if ('focus' in c) { c.navigate(url); return c.focus(); } }
    return self.clients.openWindow(url);
  }));
});
`;

// GET handlers for the three app files. Returns true when it answered.
export function pushStatic(req, res) {
  const path = (req.url || "").split("?")[0];
  if (path === "/manifest.webmanifest") {
    res.writeHead(200, { "content-type": "application/manifest+json", "cache-control": "no-cache" }); res.end(MANIFEST); return true;
  }
  if (path === "/sw.js") {
    // Service-Worker-Allowed is not needed: it lives at the root and claims the root.
    res.writeHead(200, { "content-type": "text/javascript; charset=utf-8", "cache-control": "no-cache" }); res.end(SW); return true;
  }
  const m = /^\/icons\/genkan-(192|512)\.png$/.exec(path);
  if (m && ICONS[m[1]]) {
    res.writeHead(200, { "content-type": "image/png", "cache-control": "max-age=86400" }); res.end(ICONS[m[1]]); return true;
  }
  return false;
}

// POST /api/push { action: "subscribe", subscription: {endpoint, keys:{p256dh, auth}}, label }
//              | { action: "unsubscribe", endpoint }
// Behind the dashboard's token and cross-site guard, like every other control.
const LABEL_RE = /^[A-Za-z0-9 _-]{1,24}$/;
export async function pushApi(q, body, res) {
  const reply = (code, ok, out) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify({ ok, out })); };
  if (DEMO) return reply(200, true, "This is the demo, so no phone is signed up.");
  const action = String(body?.action || "");
  if (action === "subscribe") {
    const s = body?.subscription || {}, endpoint = String(s.endpoint || ""), p256dh = String(s.keys?.p256dh || ""), auth = String(s.keys?.auth || "");
    const label = String(body?.label || "").trim() || "My phone";
    if (!endpointOk(endpoint)) return reply(400, false, "That is not a push service Genkan recognises.");
    if (!keysOk(p256dh, auth)) return reply(400, false, "That phone's keys are not valid.");
    if (!LABEL_RE.test(label)) return reply(400, false, "A name of up to 24 letters, numbers, spaces, _ or -.");
    const [row] = await q(`INSERT INTO push_subscriptions(endpoint, p256dh, auth, label) VALUES ($1,$2,$3,$4)
                             ON CONFLICT (endpoint) DO UPDATE SET p256dh=EXCLUDED.p256dh, auth=EXCLUDED.auth, label=EXCLUDED.label
                           RETURNING id`, [endpoint, p256dh, auth, label]);
    const target = `webpush:${row.id}`;
    const [have] = await q("SELECT 1 FROM notify_routes WHERE target=$1", [target]);
    if (!have) {
      // warn and above, every category, quiet 22:00 to 07:00 with urgent let
      // through: the same as a new route made anywhere else. Changeable below.
      await q(`INSERT INTO notify_routes(name, kind, target, min_severity, categories, quiet_start_min, quiet_end_min, quiet_urgent, include_detail)
               VALUES ($1,'webpush',$2,'warn','{}',1320,420,true,false)`, [`phone-${row.id}`, target]);
    } else {
      await q("UPDATE notify_routes SET enabled=true WHERE target=$1", [target]);
    }
    return reply(200, true, `This phone (${label}) will get Genkan's alerts. Send it a test from the route list.`);
  }
  if (action === "unsubscribe") {
    const endpoint = String(body?.endpoint || "");
    const rows = await q("DELETE FROM push_subscriptions WHERE endpoint=$1 RETURNING id", [endpoint]);
    for (const r of rows) await q("DELETE FROM notify_routes WHERE target=$1", [`webpush:${r.id}`]);
    return reply(200, true, rows.length ? "This phone will no longer get Genkan's alerts." : "This phone was not signed up.");
  }
  return reply(400, false, "That is not a push control.");
}

// The card on the Notifications page: sign this phone up, or off, and the
// phones already signed up (by name only: an endpoint is never shown).
export async function pushCard(q) {
  if (DEMO) return "";
  const phones = await q("SELECT id, label, created_ts FROM push_subscriptions ORDER BY id").catch(() => []);
  const list = phones.length ? `<p class="sub">Signed up: ${phones.map(p => esc(p.label)).join(", ")}.</p>` : "";
  if (!VAPID_PUBLIC) return `<div class="card"><h3>This phone</h3><p class="sub">Alerts straight to a phone, as the
    phone's own notifications, need web push set up on this box once:
    <code>node dashboard/webpush.mjs keys</code>, add the three lines it prints to <code>secrets.env</code>, and restart the
    dashboard. docs/NOTIFICATIONS.md, "On the phone itself".</p>${list}</div>`;
  return `<div class="card" id="pushcard"><h3>This phone</h3>
    <p class="sub">Get Genkan's alerts on this phone as its own notifications. On a phone, add the dashboard to your
      home screen first (your browser's menu, "Add to home screen" or "Install app"), open it from there, then tap below.
      It must be the dashboard's https address. The alert is encrypted for this phone; the phone maker's push service
      carries it and cannot read it.</p>${list}
    <p><button type="button" class="btn" id="pushon">Send Genkan alerts to this phone</button>
       <button type="button" class="btn" id="pushoff" hidden>Stop alerts on this phone</button></p>
    <script>
    document.addEventListener('DOMContentLoaded',function(){
      var KEY='${esc(VAPID_PUBLIC)}', on=document.getElementById('pushon'), off=document.getElementById('pushoff');
      function msg(t){say(t);}
      function key(){var p='='.repeat((4-KEY.length%4)%4),b=atob((KEY+p).replace(/-/g,'+').replace(/_/g,'/')),a=new Uint8Array(b.length);for(var i=0;i<b.length;i++)a[i]=b.charCodeAt(i);return a;}
      if(!window.isSecureContext||!('serviceWorker' in navigator)||!('PushManager' in window)){
        on.disabled=true;msg('Alerts to a phone need the dashboard open at its https address, in a browser that supports them.');return;}
      navigator.serviceWorker.register('/sw.js').then(function(reg){return reg.pushManager.getSubscription();})
        .then(function(s){if(s){off.hidden=false;on.textContent='Sign this phone up again';}}).catch(function(){});
      on.onclick=async function(){
        try{var perm=await Notification.requestPermission();if(perm!=='granted'){msg('Notifications are switched off for this site. Allow them in the browser settings, then try again.');return;}
          var reg=await navigator.serviceWorker.register('/sw.js');await navigator.serviceWorker.ready;
          // A sign-up made with this box's old key (the keys were made again)
          // can never be sent to: drop it here and on the box, and sign up afresh.
          var sub=await reg.pushManager.getSubscription(),k=key(),o=sub&&sub.options&&sub.options.applicationServerKey;
          if(sub&&!(o&&o.byteLength===k.length&&new Uint8Array(o).every(function(b,i){return b===k[i];}))){
            await post('/api/push',{action:'unsubscribe',endpoint:sub.endpoint});await sub.unsubscribe();sub=null;}
          if(!sub)sub=await reg.pushManager.subscribe({userVisibleOnly:true,applicationServerKey:k});
          var label=(prompt('A name for this phone','My phone')||'My phone').replace(/[^A-Za-z0-9 _-]/g,'').slice(0,24)||'My phone';
          var r=await post('/api/push',{action:'subscribe',subscription:sub.toJSON(),label:label});
          msg((r.j&&r.j.out)||'Done.');if(r.r.ok)setTimeout(function(){location.reload();},1200);
        }catch(e){msg('This phone could not be signed up: '+e.message);}};
      off.onclick=async function(){
        try{var reg=await navigator.serviceWorker.getRegistration('/');var sub=reg&&await reg.pushManager.getSubscription();
          if(!sub){msg('This phone was not signed up.');return;}
          var r=await post('/api/push',{action:'unsubscribe',endpoint:sub.endpoint});await sub.unsubscribe();
          msg((r.j&&r.j.out)||'Done.');setTimeout(function(){location.reload();},1200);
        }catch(e){msg('That did not work: '+e.message);}};
    });
    </script></div>`;
}
