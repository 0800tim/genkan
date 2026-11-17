// The camera hub's page: live view, pan and tilt, a look round, and a
// snapshot, for the cameras a parent has named for the hub
// (`genkan iot set <camera> reachable_from_hub yes`). The firewall half, and
// what it does and does not let through, is DECISIONS.md "A camera hub on
// the host" (2026-11-16); this file is the part a parent touches.
//
// Three rules shape everything here:
//   * Nothing is kept. The live view and the snapshot are streamed straight
//     from go2rtc to the browser and never written to disk, because the
//     children may be on camera. Recording is not built.
//   * A camera's login never leaves this process. It is read from the
//     environment (secrets.env, gitignored), sent only to the camera, and
//     never put in a page, a reply, an error or a log line.
//   * Only cameras the firewall would let the hub reach are offered, from the
//     same view (hub_camera_ips) the gateway fills @hub_cams from, so the page
//     and the firewall cannot disagree about which cameras exist.
//
// Streams come from go2rtc (config/cameras/, bin/genkan-cameras), which pulls
// RTSP from the cameras and serves them on loopback only, behind a password.
// Pan and tilt are ONVIF, spoken here directly: three SOAP calls do not
// justify a dependency.
import { recordMotion, recorderStatus, listRecordings, cloudReady, deleteClip } from "./recorder.mjs";
import { request } from "node:http";
import { readFileSync, statSync } from "node:fs";
import { createHash, randomBytes } from "node:crypto";

const DEMO = process.env.GENKAN_DEMO === "1";
const ONVIF_PORT = Number(process.env.GENKAN_CAMERA_ONVIF_PORT || 2020);
const GO2RTC = new URL(process.env.GENKAN_GO2RTC_URL || "http://127.0.0.1:1984");
const GO2RTC_USER = process.env.GENKAN_GO2RTC_USER || "genkan";
const GO2RTC_PASS = process.env.GENKAN_GO2RTC_PASS || "";
const esc = s => String(s ?? "").replace(/[&<>"']/g, c =>
  ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));

// The cameras named for the hub. hub_camera_ips is granted to kids_app (the
// dashboard's role) and already insists on an active smart device with a
// reserved address. A database that has not been given the view yet simply
// has no cameras.
export async function cameraList(q) {
  return q(`SELECT d.id, coalesce(d.label, d.hostname, 'camera '||d.id) AS name, h.ip, d.mac::text AS mac
              FROM hub_camera_ips h JOIN devices d ON host(d.reserved_ip) = h.ip AND d.is_active
             ORDER BY 2`).catch(() => []);
}

// A camera's login, keyed by its MAC so a rename cannot lose it:
// GENKAN_CAMERA_CCDDEE000001_USER / _PASS, falling back to GENKAN_CAMERA_USER
// / _PASS for a household where every camera shares one camera account.
//
// Read from the environment first, then from secrets.env itself (as data,
// never run), re-read when it changes: a camera added with
// `genkan-cameras add` works without restarting the dashboard.
const SECRETS_FILE = process.env.GENKAN_SECRETS || new URL("../secrets.env", import.meta.url).pathname;
let secretsCache = { mtime: -1, vals: {} };
function fileSecret(k) {
  try {
    const st = statSync(SECRETS_FILE);
    if (st.mtimeMs !== secretsCache.mtime) {
      const vals = {};
      for (const l of readFileSync(SECRETS_FILE, "utf8").split("\n")) {
        const m = /^\s*(?:export\s+)?(GENKAN_CAMERA_[A-Z0-9_]+)=(.*)$/.exec(l);
        if (m) vals[m[1]] = m[2].trim().replace(/^(['"])(.*)\1$/, "$2");
      }
      secretsCache = { mtime: st.mtimeMs, vals };
    }
    return secretsCache.vals[k] || "";
  } catch { return ""; }
}
// The file wins over the environment the dashboard started with: a camera
// account password changed with `genkan-cameras add` must reach pan, tilt and
// the motion watch at once, not at the next restart (the old one, tried every
// few seconds, can lock the camera's account).
const sec = k => fileSecret(k) || process.env[k] || "";
export function cameraLogin(mac) {
  const k = String(mac || "").replace(/[^0-9a-f]/gi, "").toUpperCase();
  const user = sec(`GENKAN_CAMERA_${k}_USER`) || sec("GENKAN_CAMERA_USER");
  const pass = sec(`GENKAN_CAMERA_${k}_PASS`) || sec("GENKAN_CAMERA_PASS");
  return user && pass ? { user, pass } : null;
}

// The name go2rtc knows a camera's stream by. bin/genkan-cameras writes the
// same name into go2rtc's config.
export const streamName = id => `cam${Number(id)}`;

// ---- ONVIF ----------------------------------------------------------------
// WS-Security UsernameToken with a password digest: base64(SHA1(nonce +
// created + password)). The password itself is never on the wire.
function wsse(user, pass, extra = "") {
  const nonce = randomBytes(16);
  const created = new Date().toISOString().replace(/\.\d+Z$/, "Z");
  const digest = createHash("sha1").update(Buffer.concat([nonce, Buffer.from(created), Buffer.from(pass)])).digest("base64");
  return `<s:Header>${extra}<Security s:mustUnderstand="1" xmlns="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-secext-1.0.xsd">
<UsernameToken><Username>${esc(user)}</Username>
<Password Type="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-username-token-profile-1.0#PasswordDigest">${digest}</Password>
<Nonce EncodingType="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-soap-message-security-1.0#Base64Binary">${nonce.toString("base64")}</Nonce>
<Created xmlns="http://docs.oasis-open.org/wss/2004/01/oasis-200401-wss-wssecurity-utility-1.0.xsd">${created}</Created>
</UsernameToken></Security></s:Header>`;
}

// One SOAP call to the camera. Always to the camera's own address and ONVIF
// port: a path the camera hands back (an XAddr) is used for its path only, so
// a camera cannot point the dashboard at some other machine.
function soap(ip, path, login, inner, timeout = 5000, extraHeader = "") {
  const body = `<?xml version="1.0" encoding="UTF-8"?>
<s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" xmlns:tds="http://www.onvif.org/ver10/device/wsdl"
 xmlns:trt="http://www.onvif.org/ver10/media/wsdl" xmlns:tptz="http://www.onvif.org/ver20/ptz/wsdl"
 xmlns:tev="http://www.onvif.org/ver10/events/wsdl" xmlns:wsnt="http://docs.oasis-open.org/wsn/b-2"
 xmlns:a="http://www.w3.org/2005/08/addressing"
 xmlns:tt="http://www.onvif.org/ver10/schema">${wsse(login.user, login.pass, extraHeader)}<s:Body>${inner}</s:Body></s:Envelope>`;
  return new Promise((resolve, reject) => {
    const r = request({ host: ip, port: ONVIF_PORT, path, method: "POST", timeout,
      headers: { "content-type": "application/soap+xml; charset=utf-8", "content-length": Buffer.byteLength(body) } },
      res => { let t = ""; res.setEncoding("utf8"); res.on("data", c => { if (t.length < 200000) t += c; });
        res.on("end", () => res.statusCode === 200 ? resolve(t)
          : reject(new Error(/NotAuthorized|Sender/.test(t) ? "the camera refused the login" : `the camera answered ${res.statusCode}`))); });
    r.on("timeout", () => r.destroy(new Error("the camera did not answer")));
    r.on("error", e => reject(new Error(/did not answer/.test(e.message) ? e.message : "the camera could not be reached")));
    r.end(body);
  });
}

const pathOf = (x, fallback) => { try { return new URL(x).pathname || fallback; } catch { return fallback; } };
const onvifCache = new Map();   // ip -> { ptz, token }, kept for the life of the process

async function onvifTarget(ip, login) {
  if (onvifCache.has(ip)) return onvifCache.get(ip);
  const caps = await soap(ip, "/onvif/device_service", login,
    `<tds:GetCapabilities><tds:Category>All</tds:Category></tds:GetCapabilities>`);
  const xaddr = name => (caps.match(new RegExp(`<(?:\\w+:)?${name}>[\\s\\S]*?<(?:\\w+:)?XAddr>([^<]+)<`)) || [])[1];
  const media = pathOf(xaddr("Media"), "/onvif/service");
  const ptz = pathOf(xaddr("PTZ"), "/onvif/service");
  const prof = await soap(ip, media, login, `<trt:GetProfiles/>`);
  const token = (prof.match(/<(?:\w+:)?Profiles[^>]*\btoken="([^"]+)"/) || [])[1];
  if (!token) throw new Error("the camera listed no video profile");
  const t = { ptz, token: token.replace(/[^\w.-]/g, "") };
  onvifCache.set(ip, t);
  return t;
}

const DIRS = { left: [-0.5, 0], right: [0.5, 0], up: [0, 0.5], down: [0, -0.5] };
const sleep = ms => new Promise(r => setTimeout(r, ms));

async function move(ip, login, dir, ms) {
  const [x, y] = DIRS[dir];
  const t = await onvifTarget(ip, login);
  await soap(ip, t.ptz, login, `<tptz:ContinuousMove><tptz:ProfileToken>${t.token}</tptz:ProfileToken>
<tptz:Velocity><tt:PanTilt x="${x}" y="${y}"/></tptz:Velocity><tptz:Timeout>PT${Math.ceil(ms / 1000)}S</tptz:Timeout></tptz:ContinuousMove>`);
  await sleep(ms);
  await stop(ip, login);
}
async function stop(ip, login) {
  const t = await onvifTarget(ip, login);
  await soap(ip, t.ptz, login, `<tptz:Stop><tptz:ProfileToken>${t.token}</tptz:ProfileToken>
<tptz:PanTilt>true</tptz:PanTilt><tptz:Zoom>false</tptz:Zoom></tptz:Stop>`);
}

// "Look around": a slow pan to one side, across to the other, and back to
// where it started, with a pause at each end so the live view has time to
// show the room. Timed rather than positioned, because absolute positions
// differ between cameras; a camera that reaches its end stop just waits there.
// One at a time per camera: a second press while it is going is refused.
const sweeping = new Set();
// GENKAN_CAMERA_SWEEP_SCALE shrinks it for test/cameras-test.sh and nothing else.
const SCALE = Math.min(1, Math.max(0.01, Number(process.env.GENKAN_CAMERA_SWEEP_SCALE || 1)));
const SWEEP = [["left", 3000], ["pause", 1500], ["right", 6000], ["pause", 1500], ["left", 3000]].map(([d, ms]) => [d, Math.round(ms * SCALE)]);
async function sweep(ip, login) {
  for (const [d, ms] of SWEEP) { if (d === "pause") await sleep(ms); else await move(ip, login, d, ms); }
}

// Hold to move, the way the Tapo app's pad works: "start" sets the camera
// moving and keeps it moving while the button is held (the page repeats it
// every second), "stop" ends it. If the stop never arrives (a closed tab, a
// phone that went to sleep mid-press) the dashboard stops the camera itself
// HOLD_MS after the last start, so a camera is never left spinning.
const HOLD_MS = Math.max(300, Number(process.env.GENKAN_CAMERA_HOLD_MS || 2500));
const holds = new Map();   // camera id -> timer for the safety stop
async function start(cam, login, dir) {
  const [x, y] = DIRS[dir];
  const t = await onvifTarget(cam.ip, login);
  await soap(cam.ip, t.ptz, login, `<tptz:ContinuousMove><tptz:ProfileToken>${t.token}</tptz:ProfileToken>
<tptz:Velocity><tt:PanTilt x="${x}" y="${y}"/></tptz:Velocity><tptz:Timeout>PT${Math.ceil(HOLD_MS / 1000)}S</tptz:Timeout></tptz:ContinuousMove>`);
  clearTimeout(holds.get(cam.id));
  holds.set(cam.id, setTimeout(() => { holds.delete(cam.id); stop(cam.ip, login).catch(() => {}); }, HOLD_MS));
}

// Saved positions: ONVIF presets, which the camera itself keeps (a Tapo's
// own saved positions are the same list). Tokens and names are checked before
// they go anywhere near the camera.
const TOKEN_RE = /^[\w.-]{1,64}$/, NAME_RE = /^[A-Za-z0-9 _-]{1,20}$/;
async function presets(cam, login) {
  const t = await onvifTarget(cam.ip, login);
  const x = await soap(cam.ip, t.ptz, login, `<tptz:GetPresets><tptz:ProfileToken>${t.token}</tptz:ProfileToken></tptz:GetPresets>`);
  const out = [];
  for (const m of x.matchAll(/<(?:\w+:)?Preset\b[^>]*\btoken="([^"]+)"[^>]*>([\s\S]*?)<\/(?:\w+:)?Preset>/g)) {
    const name = ((m[2].match(/<(?:\w+:)?Name>([^<]*)</) || [])[1] || m[1]).trim();
    if (TOKEN_RE.test(m[1])) out.push({ token: m[1], name: name.slice(0, 40) });
  }
  return out;
}

// POST /api/camera { id, action, ... }:
//   move {dir, ms}   a nudge          start {dir}   hold to move     stop
//   sweep            look around      presets       list saved positions
//   goto {token}     go to one        save {name}   save where it is looking now
const ACTIONS = ["move", "start", "stop", "sweep", "presets", "goto", "save", "delete-clip"];
export async function cameraApi(q, body, res) {
  const reply = (code, ok, out, extra = {}) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify({ ok, out, ...extra })); };
  const id = Number(body?.id), action = String(body?.action || "");
  if (!Number.isInteger(id) || !ACTIONS.includes(action)) return reply(400, false, "That is not a camera control.");
  if (DEMO) return reply(200, true, "This is the demo, so there is no camera to move.", { presets: [] });
  const cam = (await cameraList(q)).find(c => c.id === id);
  if (!cam) return reply(404, false, "That camera is not set up for the hub. Name it with: genkan iot set <camera> reachable_from_hub yes");
  // Deleting a recorded clip needs no camera login: the clip is on this box.
  if (action === "delete-clip") { const r = await deleteClip(cam.id, String(body.clip || "")); return reply(r.ok ? 200 : 400, r.ok, r.out); }
  const login = cameraLogin(cam.mac);
  if (!login) return reply(409, false, `No login is saved for ${cam.name}. Add it to secrets.env (docs/CAMERAS.md says how).`);
  const dirOk = () => Object.hasOwn(DIRS, String(body.dir));
  try {
    if (action === "stop") { clearTimeout(holds.get(id)); holds.delete(id); await stop(cam.ip, login); return reply(200, true, ""); }
    if (action === "move" || action === "start") {
      if (!dirOk()) return reply(400, false, "Left, right, up or down.");
      if (action === "start") { await start(cam, login, body.dir); return reply(200, true, ""); }
      await move(cam.ip, login, body.dir, Math.min(2000, Math.max(150, Number(body.ms) || 500)));
      return reply(200, true, "");
    }
    if (action === "presets") return reply(200, true, "", { presets: await presets(cam, login) });
    if (action === "goto") {
      const token = String(body.token || "");
      if (!TOKEN_RE.test(token)) return reply(400, false, "That is not a saved position.");
      const t = await onvifTarget(cam.ip, login);
      await soap(cam.ip, t.ptz, login, `<tptz:GotoPreset><tptz:ProfileToken>${t.token}</tptz:ProfileToken><tptz:PresetToken>${token}</tptz:PresetToken></tptz:GotoPreset>`);
      return reply(200, true, "");
    }
    if (action === "save") {
      const name = String(body.name || "").trim();
      if (!NAME_RE.test(name)) return reply(400, false, "A name of up to 20 letters, numbers, spaces, _ or -.");
      const t = await onvifTarget(cam.ip, login);
      await soap(cam.ip, t.ptz, login, `<tptz:SetPreset><tptz:ProfileToken>${t.token}</tptz:ProfileToken><tptz:PresetName>${esc(name)}</tptz:PresetName></tptz:SetPreset>`);
      return reply(200, true, `Saved "${name}".`, { presets: await presets(cam, login) });
    }
    if (sweeping.has(id)) return reply(409, false, `${cam.name} is already looking around.`);
    sweeping.add(id);
    sweep(cam.ip, login).catch(() => {}).finally(() => sweeping.delete(id));
    return reply(200, true, `${cam.name} is looking around. It takes about 15 seconds.`);
  } catch (e) {
    // e.message is one of the fixed phrases in soap(); nothing from the
    // camera's reply and nothing from the login is ever passed through.
    onvifCache.delete(cam.ip);
    return reply(502, false, `${cam.name}: ${e.message}.`);
  }
}

// GET /cameras/<id>/live.mp4 (the full picture), live-sd.mp4 (720p) and
// snapshot.jpg, streamed from go2rtc and never stored or cached. The live
// views are fragmented MP4 with the camera's sound as FLAC (go2rtc turns the
// camera's A-law into it), which current browsers play in a plain <video>
// with no transcoding on this box.
// Live views open at once, per camera, are capped: each holds a go2rtc
// consumer and the bandwidth it pulls, and any tailnet device can ask.
const MAX_VIEWERS = Math.max(1, Number(process.env.GENKAN_CAMERA_MAX_VIEWERS || 4));
const viewers = new Map();
export async function cameraMedia(q, req, res, id, kind) {
  const fail = (code, t) => { res.writeHead(code, { "content-type": "text/plain; charset=utf-8", "cache-control": "no-store" }); res.end(t); };
  if (DEMO) return fail(404, "This is the demo, so there is no camera.");
  const cam = (await cameraList(q)).find(c => c.id === Number(id));
  if (!cam) return fail(404, "That camera is not set up for the hub.");
  const live = kind === "live" || kind === "live-sd";
  if (live) {
    if ((viewers.get(cam.id) || 0) >= MAX_VIEWERS) return fail(429, `${cam.name} already has ${MAX_VIEWERS} live views open. Close one and try again.`);
    viewers.set(cam.id, (viewers.get(cam.id) || 0) + 1);
    res.on("close", () => viewers.set(cam.id, Math.max(0, (viewers.get(cam.id) || 1) - 1)));
  }
  if (kind === "thumb") return serveThumbStill(cam.id, res, fail);
  const src = streamName(cam.id) + (kind === "live-sd" ? "_sd" : "");
  // ?nosound: the page's fallback for a browser that cannot play FLAC in MP4.
  const sound = !/[?&]nosound\b/.test(req.url || "");
  const path = live ? `/api/stream.mp4?src=${src}${sound ? "&mp4=flac" : ""}` : `/api/frame.jpeg?src=${src}`;
  const up = request({ host: GO2RTC.hostname, port: GO2RTC.port || 80, path, method: "GET",
    headers: GO2RTC_PASS ? { authorization: "Basic " + Buffer.from(`${GO2RTC_USER}:${GO2RTC_PASS}`).toString("base64") } : {} },
    r => {
      if (r.statusCode !== 200) { r.resume(); return fail(502, "The camera stream is not available right now. bin/genkan-cameras status says why."); }
      res.writeHead(200, { "content-type": r.headers["content-type"] || (live ? "video/mp4" : "image/jpeg"),
                           "cache-control": "no-store", "x-content-type-options": "nosniff" });
      r.pipe(res);
    });
  up.on("error", () => { if (!res.headersSent) fail(502, "The camera hub (go2rtc) is not running. Start it with: genkan-cameras up"); else res.destroy(); });
  // A closed tab must stop the stream, or go2rtc keeps pulling video for nobody.
  res.on("close", () => up.destroy());
  up.end();
}

// The grid's stills. Each one makes go2rtc open the camera and decode a frame,
// so one still per camera is fetched at a time and kept for 8 seconds, however
// many phones have the grid open, and a camera that does not answer gives up
// after 8 seconds instead of piling requests up behind it.
const stills = new Map();   // id -> { at, buf, type, pending }
const STILL_MS = Math.max(100, Number(process.env.GENKAN_CAMERA_STILL_MS || 8000));
function fetchStill(id) {
  return new Promise(resolve => {
    const up = request({ host: GO2RTC.hostname, port: GO2RTC.port || 80, path: `/api/frame.jpeg?src=${streamName(id)}_sd`, method: "GET", timeout: STILL_MS,
      headers: GO2RTC_PASS ? { authorization: "Basic " + Buffer.from(`${GO2RTC_USER}:${GO2RTC_PASS}`).toString("base64") } : {} },
      r => {
        if (r.statusCode !== 200) { r.resume(); return resolve(null); }
        const parts = []; let n = 0;
        r.on("data", c => { n += c.length; if (n > 4e6) { up.destroy(); return resolve(null); } parts.push(c); });
        r.on("end", () => resolve({ buf: Buffer.concat(parts), type: r.headers["content-type"] || "image/jpeg" }));
        r.on("error", () => resolve(null));
      });
    up.on("timeout", () => up.destroy(new Error("timeout")));
    up.on("error", () => resolve(null));
    up.end();
  });
}
async function serveThumbStill(id, res, fail) {
  let s = stills.get(id);
  if (!s || (!s.pending && Date.now() - s.at > STILL_MS)) {
    s = { at: s?.at || 0, buf: s?.buf || null, type: s?.type || "image/jpeg", pending: null };
    stills.set(id, s);
    s.pending = fetchStill(id).then(got => { if (got) Object.assign(s, { at: Date.now(), buf: got.buf, type: got.type }); else Object.assign(s, { at: Date.now(), buf: null }); s.pending = null; return got; });
  }
  if (s.pending) await s.pending;
  if (!s.buf) return fail(502, "The camera stream is not available right now. bin/genkan-cameras status says why.");
  res.writeHead(200, { "content-type": s.type, "cache-control": "no-store", "x-content-type-options": "nosniff" });
  res.end(s.buf);
}

// ---- the page ---------------------------------------------------------------
// Laid out after the Tapo app, from Tim's screenshots (2026-11-17): the
// picture on top with its quality, sound and full-screen controls on it; a row
// of big icons under it; the round pad; the saved positions. In full screen
// the picture fills the phone, a back arrow sits top left, and a strip pulls
// out from the right edge (snapshot, record, pan and tilt, talk, call); its
// pan-and-tilt button lays a see-through joystick over the picture.
// Recording and talk-back are not built: their buttons say so.
const I = {
  snap: '<path d="M4 8h3l2-3h6l2 3h3v11H4z"/><circle cx="12" cy="13" r="3.5"/>',
  rec: '<rect x="3" y="7" width="13" height="10" rx="2"/><path d="M16 11l5-3v8l-5-3z"/>',
  ptz: '<circle cx="12" cy="12" r="3"/><path d="M12 2l2.5 3h-5zM12 22l-2.5-3h5zM2 12l3-2.5v5zM22 12l-3 2.5v-5z" fill="currentColor"/>',
  mic: '<rect x="9" y="3" width="6" height="11" rx="3"/><path d="M5 11a7 7 0 0 0 14 0M12 18v3"/>',
  call: '<path d="M5 4h4l2 5-2.5 1.5a11 11 0 0 0 5 5L15 13l5 2v4a2 2 0 0 1-2 2A16 16 0 0 1 3 6a2 2 0 0 1 2-2z"/>',
  sound: '<path d="M4 9h4l5-4v14l-5-4H4z"/><path d="M16 9a4 4 0 0 1 0 6M18.5 6.5a8 8 0 0 1 0 11"/>',
  mute: '<path d="M4 9h4l5-4v14l-5-4H4z"/><path d="M16 9l5 6M21 9l-5 6"/>',
  full: '<path d="M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5"/>',
  back: '<path d="M15 4l-8 8 8 8"/>',
  more: '<path d="M9 4l8 8-8 8"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M12 2v3M12 19v3M2 12h3M19 12h3M4.9 4.9l2.1 2.1M17 17l2.1 2.1M4.9 19.1L7 17M17 7l2.1-2.1"/>',
};
const ic = n => `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">${I[n]}</svg>`;

const PAGE_CSS = `<style>
.cam{padding:0;overflow:hidden}
.cam h3{margin:12px 14px 8px;font-size:16px;display:flex;align-items:center;gap:8px}
.camv{position:relative;background:#000;aspect-ratio:16/9;width:100%;overflow:hidden;color:#fff;user-select:none;-webkit-user-select:none}
.camv .vwrap,.camv video,.camv img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;display:block}
.camv button{background:none;border:0;color:#fff;cursor:pointer;display:grid;place-items:center;padding:0}
.camv svg{width:26px;height:26px;filter:drop-shadow(0 1px 2px rgba(0,0,0,.7))}
.ov{position:absolute;display:flex;align-items:center;gap:6px;z-index:3}
.ov-tl{top:8px;left:10px;font-size:13px;font-weight:600;text-shadow:0 1px 3px #000}
.ov-tl .live{background:#e5383b;color:#fff;border-radius:4px;padding:1px 6px;font-size:11px;letter-spacing:.06em}
.ov-bl{bottom:6px;left:6px}.ov-br{bottom:6px;right:6px}
.ov-bl button{font:600 14px/1 system-ui;min-width:56px;min-height:40px;text-shadow:0 1px 3px #000}
.ov-br button{width:44px;height:44px}
.fsui{display:none}
.camv:fullscreen .fsui,.camv:-webkit-full-screen .fsui{display:flex}
.camv:fullscreen,.camv:-webkit-full-screen{aspect-ratio:auto;width:100vw;height:100vh}
.fs-back{top:10px;left:10px}.fs-back button{width:48px;height:48px}
.fs-side{top:0;bottom:0;right:0;align-items:center;gap:0}
.fs-side .handle{width:28px;height:64px;background:rgba(0,0,0,.35);border-radius:14px 0 0 14px}
.fs-side .handle svg{width:20px;height:20px}
.fs-strip{display:flex;flex-direction:column;gap:6px;padding:10px 8px;margin-right:10px;background:rgba(30,30,34,.82);border-radius:28px}
.fs-side.closed .fs-strip{display:none}
/* The pull-out arrow points the way the strip will move: left to bring it out,
   right to put it away (Tim, 2026-11-17: it was the wrong way round). */
.fs-side.closed .handle svg{transform:rotate(180deg)}
.fs-strip button{width:48px;height:48px;border-radius:50%}
.fs-strip button.on{background:#1e88e5}
.fs-strip button[aria-disabled=true]{opacity:.45}
/* Tim, 2026-11-17: about twice the size it needed to be. 112px across, the
   arrows still 45px so a thumb finds them. */
.joy{position:absolute;left:3%;bottom:10%;width:112px;height:112px;border-radius:50%;
  background:rgba(255,255,255,.18);border:1px solid rgba(255,255,255,.35);z-index:3;touch-action:none}
.camv .joy.off{display:none!important}
.camv:fullscreen .ov-tl,.camv:-webkit-full-screen .ov-tl{left:66px;top:18px}
.camv:fullscreen .ov-br,.camv:-webkit-full-screen .ov-br{right:96px}
.camv:fullscreen .ov-br .fsbtn,.camv:-webkit-full-screen .ov-br .fsbtn{display:none}
.joy button{position:absolute;width:40%;height:40%;border-radius:50%;font-size:13px;touch-action:none;padding:0}
.joy .u{left:30%;top:0}.joy .d{left:30%;bottom:0}.joy .l{left:0;top:30%}.joy .r{right:0;top:30%}
.joy .c{left:35%;top:35%;width:30%;height:30%;border:2px solid rgba(255,255,255,.9)}
.camicons{display:flex;justify-content:space-around;padding:12px 6px;border-bottom:1px solid var(--line)}
.camicons button,.camicons a{display:flex;flex-direction:column;align-items:center;gap:4px;background:none;border:0;color:var(--ink);
  font-size:12px;min-width:60px;min-height:52px;text-decoration:none;cursor:pointer}
.camicons svg{width:28px;height:28px}
.camicons [aria-disabled=true]{opacity:.45}
.campad{position:relative;width:230px;height:230px;margin:18px auto 10px;border-radius:50%;background:var(--surface);
  border:1px solid var(--line);touch-action:none;user-select:none;-webkit-user-select:none}
.campad button{position:absolute;width:66px;height:66px;border-radius:50%;font-size:20px;background:none;border:0;color:#1e88e5;touch-action:none;cursor:pointer}
.campad .u{left:82px;top:6px}.campad .d{left:82px;bottom:6px}.campad .l{left:6px;top:82px}.campad .r{right:6px;top:82px}
.campad .c{left:70px;top:70px;width:90px;height:90px;border:5px solid var(--ink);color:var(--ink);font-size:13px}
.campre{display:flex;gap:10px;overflow-x:auto;padding:4px 14px 16px}
.campre button{flex:none;min-width:96px;min-height:64px;border-radius:12px;border:1.5px dashed var(--line);background:none;color:var(--ink);font-size:14px;cursor:pointer}
.campre button.saved{border-style:solid;background:var(--surface)}
.camfoot{display:flex;gap:14px;justify-content:space-between;align-items:center;padding:0 14px 14px;font-size:14px}
.camrec{margin-top:16px;border-top:1px solid var(--line);padding-top:10px}.camrec h4{margin:0 0 4px}
.camrec ul{list-style:none;margin:6px 0 0;padding:0}.camrec li{display:flex;flex-wrap:wrap;gap:8px;align-items:center;justify-content:space-between;padding:8px 0;border-bottom:1px solid var(--line)}
.camrech{display:flex;justify-content:space-between;align-items:center;gap:8px}.camrech a{min-height:44px;display:inline-flex;align-items:center}
.camstrip{display:flex;gap:10px;overflow-x:auto;padding:4px 0 6px;scrollbar-width:thin}
.camstrip a{flex:none;width:150px;color:var(--ink);text-decoration:none;font-size:13px}
.camstrip .th{position:relative;display:block;aspect-ratio:16/9;border-radius:10px;overflow:hidden;background:#111;border-bottom:3px solid #3b82f6}
.camstrip .th.k-person{border-color:#f59e0b}.camstrip .th.k-pet{border-color:#22c55e}.camstrip .th.k-vehicle{border-color:#a855f7}
.camstrip .th img{width:100%;height:100%;object-fit:cover;display:block}
.camstrip .th i{position:absolute;left:6px;top:6px;background:#e5484d;color:#fff;font-style:normal;font-size:11px;border-radius:5px;padding:1px 5px}
.camstrip .tt{display:block;margin-top:4px;font-weight:600}.camstrip .tw{display:block;color:var(--ink-muted)}
</style>`;

const PAGE_JS = `<script>
function camMsg(t){say(t||'');}
async function camPost(b){const {r,j}=await post('/api/camera',b);if(!r.ok||j.ok===false)camMsg(j.out||'That did not work.');else if(j.out)camMsg(j.out);return j;}
var camHold=null;
function camDown(id,dir,e){if(e)e.preventDefault();camUp();camPost({id:id,action:'start',dir:dir});
  camHold={id:id,t:setInterval(function(){camPost({id:id,action:'start',dir:dir});},1000)};}
function camUp(){if(!camHold)return;clearInterval(camHold.t);var id=camHold.id;camHold=null;camPost({id:id,action:'stop'});}
['pointerup','pointercancel','blur'].forEach(function(ev){window.addEventListener(ev,camUp);});
document.addEventListener('visibilitychange',function(){if(document.hidden)camUp();});
function camBox(id){return document.querySelector('.cam[data-id="'+id+'"]');}
function camSoon(what){camMsg(what+' is not built yet.');}
function camRecs(id){if(document.fullscreenElement)document.exitFullscreen().catch(function(){});location.href='/cameras/'+id+'/recordings';}
/* The live view: go2rtc's MSE over a WebSocket, so the browser can stay on the
   newest frame (a plain MP4 download cannot, and lagged seconds behind). A
   browser with no MediaSource gets the plain MP4. */
function camPlay(id,q){var c=camBox(id),w=c.querySelector('.vwrap');c.dataset.q=q;
  if(c._ws){var old=c._ws;c._ws=null;try{old.close();}catch(e){}}
  var v=document.createElement('video');v.autoplay=true;v.playsInline=true;v.muted=c.dataset.sound!=='1';v.disableRemotePlayback=true;
  w.innerHTML='';w.appendChild(v);
  c.querySelectorAll('.bq').forEach(function(b){b.textContent=q==='sd'?'720P':'2K';});
  var MS=window.ManagedMediaSource||window.MediaSource;
  if(!MS){v.src='/cameras/'+id+'/'+(q==='sd'?'live-sd':'live')+'.mp4';return;}
  var ms=new MS();v.src=URL.createObjectURL(ms);
  ms.addEventListener('sourceopen',function(){
    var ws=new WebSocket((location.protocol==='https:'?'wss://':'ws://')+location.host+'/cameras/'+id+'/ws?q='+q);
    ws.binaryType='arraybuffer';c._ws=ws;var sb=null,queue=[];
    ws.onopen=function(){var list=['avc1.640029','avc1.64002A','avc1.640033','avc1.64001F','avc1.4D401F','avc1.42E01E','mp4a.40.2','mp4a.40.5','flac','opus'];
      ws.send(JSON.stringify({type:'mse',value:list.filter(function(x){return MS.isTypeSupported('video/mp4; codecs="'+x+'"');}).join()}));};
    function pump(){if(!sb||sb.updating)return;
      var b=v.buffered;
      if(b.length&&v.currentTime-b.start(0)>30){try{sb.remove(b.start(0),v.currentTime-10);return;}catch(e){}}
      if(queue.length){try{sb.appendBuffer(queue.shift());}catch(e){queue=[];}}
      if(b.length){var end=b.end(b.length-1);if(end-v.currentTime>1.2)v.currentTime=end-0.25;}}
    ws.onmessage=function(e){if(typeof e.data==='string'){var m={};try{m=JSON.parse(e.data);}catch(x){}
        if(m.type==='mse'&&!sb){sb=ms.addSourceBuffer(m.value);sb.mode='segments';sb.addEventListener('updateend',pump);}
        else if(m.type==='error')camMsg('The camera stream is not available right now.');return;}
      queue.push(e.data);pump();};
    ws.onclose=function(){if(c._ws===ws)setTimeout(function(){if(c._ws===ws)camPlay(id,c.dataset.q);},3000);};
  },{once:true});
  v.play().catch(function(){});}
function camQ(id){var c=camBox(id);camPlay(id,c.dataset.q==='sd'?'hd':'sd');}
function camSound(id){var c=camBox(id),v=c.querySelector('video');c.dataset.sound=c.dataset.sound==='1'?'0':'1';
  if(v){v.muted=c.dataset.sound!=='1';if(!v.muted)v.play().catch(function(){});}
  c.querySelectorAll('.bs').forEach(function(b){b.innerHTML=c.dataset.sound==='1'?b.dataset.on:b.dataset.off;b.setAttribute('aria-label',c.dataset.sound==='1'?'Sound on':'Sound off');});}
function camFull(id){var el=camBox(id).querySelector('.camv');
  if(document.fullscreenElement||document.webkitFullscreenElement){(document.exitFullscreen||document.webkitExitFullscreen).call(document);return;}
  var go=el.requestFullscreen||el.webkitRequestFullscreen;if(!go)return;
  Promise.resolve(go.call(el)).then(function(){if(screen.orientation&&screen.orientation.lock)screen.orientation.lock('landscape').catch(function(){});}).catch(function(){});}
function camStrip(id){camBox(id).querySelector('.fs-side').classList.toggle('closed');}
function camJoy(id,b){var j=camBox(id).querySelector('.joy');j.classList.toggle('off');b.classList.toggle('on',!j.classList.contains('off'));}
async function camPresets(id,list){var box=camBox(id).querySelector('.campre');if(!list){var j=await camPost({id:id,action:'presets'});list=j.presets||[];}
  box.innerHTML='';list.forEach(function(p){var b=document.createElement('button');b.type='button';b.className='saved';b.textContent=p.name;
    b.onclick=function(){camPost({id:id,action:'goto',token:p.token});};box.appendChild(b);});
  var s=document.createElement('button');s.type='button';s.textContent='+';s.setAttribute('aria-label','Save this view');
  s.onclick=async function(){var n=prompt('Name for this view (up to 20 letters)','');if(!n)return;var j=await camPost({id:id,action:'save',name:n});if(j.presets)camPresets(id,j.presets);};
  box.appendChild(s);}
/* After the whole page has loaded: this script sits above the dashboard's own,
   which defines post(), and running earlier left the saved positions empty. */
document.addEventListener('DOMContentLoaded',function(){
  document.querySelectorAll('.cam[data-ok="1"]').forEach(function(c){var id=+c.dataset.id;camPlay(id,'sd');camPresets(id);});});
</script>`;

export async function camerasPage(q, focus = null) {
  if (DEMO) return `<div class="card flat"><h2>Cameras</h2><p class="sub">This is the demo, so there are no cameras.
    On a real Genkan box this page shows the cameras you have named for the camera hub: live view in full
    quality or 720p with sound, a pad to pan and tilt, saved positions, a look round, a snapshot, and the clips
    a camera recorded when it saw movement (only if you switch that on). The cameras cannot be reached from anywhere else.</p></div>`;
  const cams = await cameraList(q);
  const intro = `<div class="card flat"><h2 style="margin-bottom:2px">Cameras</h2>
    <p class="sub">Live from your own cameras, through this box only. Only this machine can reach a camera; Genkan
      alerts you if anything else tries. Nothing is recorded unless you switch on recording for a camera in
      <a href="/cameras/settings">Camera settings</a>.</p></div>`;
  if (!cams.length) return intro + `<div class="card"><p>No cameras are set up for the hub yet. Name one with
    <code>genkan iot set "Lounge camera" reachable_from_hub yes</code>, save its login in <code>secrets.env</code>,
    then run <code>genkan-cameras up</code>. docs/CAMERAS.md has the steps.</p></div>`;
  const soundBtn = (id, cls) => `<button type="button" class="bs ${cls}" aria-label="Sound off" data-on='${ic("sound")}' data-off='${ic("mute")}' onclick="camSound(${id})">${ic("mute")}</button>`;
  const one = focus !== null ? cams.find(c => c.id === Number(focus)) : cams.length === 1 ? cams[0] : null;
  if (focus !== null && !one) return intro + `<div class="card"><p>That camera is not set up for the hub. <a href="/cameras">All cameras</a>.</p></div>`;
  if (!one) return intro + GRID_CSS + gridHtml(cams) + await newCamerasCard(q);
  return intro + GRID_CSS + switcher(cams, one.id) + PAGE_CSS + cardHtml(one, soundBtn) + PAGE_JS + (cams.length === 1 ? await newCamerasCard(q) : "");
}

// One camera's live view, pad, presets and recent clips.
function cardHtml(c, soundBtn) {
    const ok = !!cameraLogin(c.mac), id = c.id;
    return `<div class="card cam" data-id="${id}" data-ok="${ok ? 1 : 0}" data-sound="0">
    <h3>${esc(c.name)}${ok ? "" : ` <span class="sub">(no login saved, so it cannot be watched or moved)</span>`}</h3>
    <div class="camv">
      <div class="vwrap"><img alt="Latest picture from ${esc(c.name)}" src="/cameras/${id}/snapshot.jpg?t=${Date.now()}"
        onerror="this.alt='No picture: the camera or the hub is not answering.'"></div>
      <div class="ov ov-tl"><span class="live">LIVE</span><span>${esc(c.name)}</span></div>
      <div class="ov ov-bl"><button type="button" class="bq" onclick="camQ(${id})" aria-label="Switch between 2K and 720p">720P</button></div>
      <div class="ov ov-br">${soundBtn(id, "")}<button type="button" class="fsbtn" onclick="camFull(${id})" aria-label="Full screen">${ic("full")}</button></div>
      <div class="ov fsui fs-back"><button type="button" onclick="camFull(${id})" aria-label="Leave full screen">${ic("back")}</button></div>
      <div class="ov fsui fs-side closed">
        <button type="button" class="handle" onclick="camStrip(${id})" aria-label="More controls">${ic("more")}</button>
        <div class="fs-strip">
          <button type="button" onclick="window.open('/cameras/${id}/snapshot.jpg','_blank')" aria-label="Snapshot">${ic("snap")}</button>
          <button type="button" onclick="camRecs(${id})" aria-label="Recordings">${ic("rec")}</button>
          <button type="button" onclick="camJoy(${id},this)" aria-label="Pan and tilt">${ic("ptz")}</button>
          <button type="button" aria-disabled="true" onclick="camSoon('Talking through the camera')" aria-label="Talk (not built yet)">${ic("mic")}</button>
          <button type="button" aria-disabled="true" onclick="camSoon('Calling through the camera')" aria-label="Call (not built yet)">${ic("call")}</button>
        </div>
      </div>
      <div class="joy fsui off" role="group" aria-label="Hold to move">
        <button type="button" class="u" aria-label="Tilt up" onpointerdown="camDown(${id},'up',event)">&#9650;</button>
        <button type="button" class="l" aria-label="Turn left" onpointerdown="camDown(${id},'left',event)">&#9664;</button>
        <button type="button" class="c" aria-label="Stop" onclick="camPost({id:${id},action:'stop'})"></button>
        <button type="button" class="r" aria-label="Turn right" onpointerdown="camDown(${id},'right',event)">&#9654;</button>
        <button type="button" class="d" aria-label="Tilt down" onpointerdown="camDown(${id},'down',event)">&#9660;</button>
      </div>
    </div>
    <div class="camicons">
      <a href="/cameras/${id}/snapshot.jpg" target="_blank" rel="noopener">${ic("snap")}<span>Snapshot</span></a>
      <button type="button" onclick="camRecs(${id})">${ic("rec")}<span>Recordings</span></button>
      <button type="button" class="bs" aria-label="Sound off" data-on='${ic("sound")}<span>Sound on</span>' data-off='${ic("mute")}<span>Sound off</span>' onclick="camSound(${id})">${ic("mute")}<span>Sound off</span></button>
      <button type="button" aria-disabled="true" onclick="camSoon('Talking through the camera')">${ic("mic")}<span>Talk</span></button>
      <button type="button" onclick="camFull(${id})">${ic("full")}<span>Full screen</span></button>
    </div>
    <div class="campad" role="group" aria-label="Hold to move">
      <button type="button" class="u" aria-label="Tilt up" onpointerdown="camDown(${id},'up',event)">&#9650;</button>
      <button type="button" class="l" aria-label="Turn left" onpointerdown="camDown(${id},'left',event)">&#9664;</button>
      <button type="button" class="c" aria-label="Stop" onclick="camPost({id:${id},action:'stop'})">Stop</button>
      <button type="button" class="r" aria-label="Turn right" onpointerdown="camDown(${id},'right',event)">&#9654;</button>
      <button type="button" class="d" aria-label="Tilt down" onpointerdown="camDown(${id},'down',event)">&#9660;</button>
    </div>
    <div class="campre" aria-label="Saved positions"></div>
    <div class="camfoot"><button type="button" class="btn" onclick="camPost({id:${id},action:'sweep'})">Look around</button>
      <a href="/cameras/settings#set-${id}">${ic("gear").replace('<svg ', '<svg style="width:18px;height:18px;vertical-align:-3px" ')} Settings</a></div>
    ${recordingsHtml(c)}
  </div>`;
}

// ---- several cameras ---------------------------------------------------------
// Laid out like the camera apps' home screen: a tile per camera with a recent
// picture (from the 720p stream, so a tile never opens the camera's 2K
// stream), its name, and what it is doing; tap for the live view. One camera
// skips straight to its live view. Tim, 2026-11-17: more cameras this week.
const GRID_CSS = `<style>
.camgrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(260px,1fr));gap:12px}
.camtile{display:block;border-radius:14px;overflow:hidden;background:var(--surface);border:1px solid var(--line);color:var(--ink);text-decoration:none}
.camtile:focus-visible{outline:3px solid var(--accent,#3b82f6)}
.camtile .ti{position:relative;aspect-ratio:16/9;background:#111}
.camtile .ti img{width:100%;height:100%;object-fit:cover;display:block}
.camtile .ti .bd{position:absolute;left:8px;top:8px;display:flex;gap:6px}
.camtile .ti .bd span{background:rgba(0,0,0,.6);color:#fff;font-size:12px;border-radius:6px;padding:2px 7px}
.camtile .ti .bd .rec{background:#e5484d}.camtile .ti .bd .mo{background:#f59e0b;color:#111}
.camtile .tn{padding:10px 12px;display:flex;justify-content:space-between;align-items:center;gap:8px;min-height:44px}
.camtile .tn b{font-size:16px}.camtile .tn span{color:var(--ink-muted);font-size:13px}
.camsw{display:flex;gap:8px;overflow-x:auto;padding:2px 0 10px;scrollbar-width:thin}
.camsw a{flex:none;min-height:44px;display:inline-flex;align-items:center;padding:0 16px;border-radius:22px;border:1px solid var(--line);
  background:var(--surface);color:var(--ink);text-decoration:none;font-size:15px}
.camsw a[aria-current="page"]{background:var(--ink);color:var(--bg,#111);border-color:var(--ink)}
</style>`;
const recent = t => t && Date.now() - t < 120000;
function tileState(c) {
  const r = recorderStatus(c.id), m = motionStatus(c.id), b = [];
  if (r.recording) b.push(`<span class="rec">REC</span>`);
  if (m && recent(m.lastEvent) && / on\b/.test(m.what || "")) b.push(`<span class="mo">Motion</span>`);
  if (!cameraLogin(c.mac)) b.push(`<span>No login</span>`);
  const note = !cameraLogin(c.mac) ? "cannot be watched yet" : r.on ? "recording on motion" : "live";
  return { badges: b.join(""), note };
}
function gridHtml(cams) {
  return `<div class="camgrid">${cams.map(c => { const s = tileState(c);
    return `<a class="camtile" href="/cameras/${c.id}" aria-label="${esc(c.name)}: open the live view">
      <span class="ti"><img alt="" data-thumb="${c.id}" src="/cameras/${c.id}/thumb.jpg?t=${Date.now()}" onerror="this.style.visibility='hidden'">
        <span class="bd">${s.badges}</span></span>
      <span class="tn"><b>${esc(c.name)}</b><span>${s.note}</span></span></a>`; }).join("")}</div>
  <script>
  /* A fresh picture on each tile every 10 seconds, only while the page is on screen. */
  setInterval(function(){if(document.hidden)return;document.querySelectorAll('img[data-thumb]').forEach(function(i){
    if(i.dataset.busy)return;i.dataset.busy=1;var n=new Image();n.onload=function(){i.src=n.src;i.style.visibility='';delete i.dataset.busy;};n.onerror=function(){delete i.dataset.busy;};n.src='/cameras/'+i.dataset.thumb+'/thumb.jpg?t='+Date.now();});},10000);
  </script>`;
}
export function switcher(cams, id, path = "") {
  if (cams.length < 2) return "";
  return `<nav class="camsw" aria-label="Cameras"><a href="/cameras">All cameras</a>${cams.map(c =>
    `<a href="/cameras/${c.id}${path}"${c.id === Number(id) ? ' aria-current="page"' : ""}>${esc(c.name)}</a>`).join("")}</nav>`;
}

// Cameras Genkan has seen on the network that are not on the hub yet: what a
// new camera looks like the day it arrives. Adding one needs its login, which
// is typed at the box, not into a web page (genkan-cameras add).
async function newCamerasCard(q) {
  const rows = await q(`SELECT e.device_id AS id, e.name, e.ip FROM device_policy_effective e JOIN devices d ON d.id = e.device_id
                         WHERE e.kind = 'camera' AND NOT e.reachable_from_hub AND d.is_active ORDER BY 2`).catch(() => []);
  if (!rows.length) return "";
  return `<div class="card"><h3>New cameras on the network</h3>
    <p class="sub">Genkan has seen ${rows.length === 1 ? "a camera" : rows.length + " cameras"} that ${rows.length === 1 ? "is" : "are"} not on the hub yet.
      To add one, give it a camera account in its own app first (on a Tapo: Camera settings, Advanced, Camera account), then on the box run the command
      beside it: it asks for that login, names the camera, and starts it here.</p>
    <ul>${rows.map(r => `<li><b>${esc(r.name)}</b> (${esc(r.ip)}): <code>genkan-cameras add ${esc(r.ip)}</code></li>`).join("")}</ul>
    <p class="sub">A new camera that is not listed may not have a fixed address yet: <code>genkan reserve</code> gives it one.</p></div>`;
}

// The clips a camera recorded on motion (dashboard/recorder.mjs), newest
// first, each played on demand: nothing loads until the parent presses play.
const when = t => new Date(t).toLocaleString("en-NZ", { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit", hour12: false });
const mins = s => s >= 90 ? `${Math.round(s / 60)} min` : `${Math.max(1, Math.round(s))} s`;
function recordingsHtml(c) {
  const st = recorderStatus(c.id), list = listRecordings(c.id, 8);
  const href = `/cameras/${c.id}/recordings`;
  if (!st.on && !list.length) return `<div class="camrec" id="recs-${c.id}"><h4>Recordings</h4><p class="sub">Off. Switch on
    "Record when the camera sees movement" in <a href="/cameras/settings">Camera settings</a>.</p></div>`;
  const state = !st.on ? "Recording is off; these are from before."
    : st.error ? `Recording is on, but ${esc(st.error)}.`
    : st.recording ? "<b>Recording now</b>: the camera sees movement."
    : "Recording on motion.";
  const cloudWarn = st.on && st.cloud.lastErr && st.cloud.waiting ? ` The cloud copy is not getting through (${esc(st.cloud.lastErr)}); ${st.cloud.waiting} piece(s) kept here until they go.` : "";
  const kind = w => /person/.test(w) ? "person" : /pet/.test(w) ? "pet" : /vehicle/.test(w) ? "vehicle" : "motion";
  return `<div class="camrec" id="recs-${c.id}"><div class="camrech"><h4>Recordings</h4><a href="${href}">All recordings &rsaquo;</a></div>
    <p class="sub">${state}${esc(cloudWarn)}</p>
    ${list.length ? `<div class="camstrip">${list.map(r => `<a href="${href}?clip=${r.id}" aria-label="${esc(r.what)} at ${esc(when(r.start))}${r.ready ? "" : ", still recording"}">
      <span class="th k-${kind(r.what)}">${r.thumb ? `<img loading="lazy" alt="" src="/cameras/${c.id}/rec/${r.id}.jpg">` : ""}${r.ready ? "" : "<i>REC</i>"}</span>
      <span class="tt">${esc(when(r.start))}</span><span class="tw">${esc(r.what)}${r.end ? ", " + mins((r.end - r.start) / 1000) : ""}</span></a>`).join("")}</div>`
      : `<p class="sub">No clips yet.</p>`}</div>`;
}

// ---- Camera settings (/cameras/settings) ------------------------------------
// One card per camera named for the hub. Everything here is a device policy
// field, written ONLY through `genkan iot set <camera> <field> <value>` (the
// dashboard's runKidnet), so the checks, the audit row and the CLI are the
// same thing. The bark listener reads them within a minute.
const BARK_FIELDS = {
  bark_alerts:       v => /^(yes|no)$/.test(v),
  bark_sensitivity:  v => ["0.2", "0.3", "0.5"].includes(v),
  bark_minutes:      v => /^\d{1,2}$/.test(v) && +v >= 1 && +v <= 30,
  bark_per_minute:   v => /^\d{1,2}$/.test(v) && +v >= 1 && +v <= 30,
  bark_repeat_min:   v => /^\d{1,3}$/.test(v) && +v <= 240,
  bark_bout_gap_min: v => /^\d{1,3}$/.test(v) && +v >= 1 && +v <= 240,
  bark_urgent:       v => /^(yes|no)$/.test(v),
  alarm_alerts:      v => /^(yes|no)$/.test(v),
  alarm_sensitivity: v => ["0.2", "0.3", "0.5"].includes(v),
  alarm_seconds:     v => /^\d{1,2}$/.test(v) && +v >= 2 && +v <= 20,
  alarm_repeat_min:  v => /^\d{1,3}$/.test(v) && +v <= 240,
  alarm_urgent:      v => /^(yes|no)$/.test(v),
  cry_alerts:        v => /^(yes|no)$/.test(v),
  cry_sensitivity:   v => ["0.2", "0.3", "0.5"].includes(v),
  cry_seconds:       v => /^\d{1,2}$/.test(v) && +v >= 2 && +v <= 15,
  cry_repeat_min:    v => /^\d{1,3}$/.test(v) && +v <= 240,
  cry_urgent:        v => /^(yes|no)$/.test(v),
  motion_alerts:     v => /^(yes|no)$/.test(v),
  motion_kinds:      v => /^(motion|people|pet|vehicle|tamper|intrusion|linecross)(,(motion|people|pet|vehicle|tamper|intrusion|linecross))*$/.test(v),
  motion_cooldown_min: v => /^\d{1,3}$/.test(v) && +v >= 1 && +v <= 240,
  motion_urgent:     v => /^(yes|no)$/.test(v),
  record_motion:     v => /^(yes|no)$/.test(v),
  record_keep_days:  v => /^\d{1,2}$/.test(v) && +v >= 1 && +v <= 60,
  record_cloud:      v => /^(yes|no)$/.test(v),
  record_cloud_days: v => /^\d{1,3}$/.test(v) && +v >= 1 && +v <= 365,
};

export async function cameraSettingsApi(q, body, res, runKidnet) {
  const reply = (code, ok, out) => { res.writeHead(code, { "content-type": "application/json" }); res.end(JSON.stringify({ ok, out })); };
  const id = Number(body?.id);
  const cam = Number.isInteger(id) ? (await cameraList(q)).find(c => c.id === id) : null;
  if (!cam) return reply(404, false, "That camera is not set up for the hub.");
  const changes = Object.entries(body?.set || {});
  if (!changes.length) return reply(400, false, "Nothing to change.");
  for (const [f, v] of changes) {
    if (f === "label") { if (!/^[\p{L}\p{N} '\u2019()&.,-]{1,40}$/u.test(String(v).trim())) return reply(400, false, "A camera's name is up to 40 letters, numbers and spaces."); continue; }
    if (!Object.hasOwn(BARK_FIELDS, f) || !BARK_FIELDS[f](String(v))) return reply(400, false, `That is not a value ${f.replace(/_/g, " ")} can take.`);
  }
  const outs = [];
  for (const [f, v] of changes) {
    if (f === "label") {
      if (String(v).trim() === cam.name) continue;
      const r = await runKidnet(["name", cam.ip, String(v).trim()]);
      if (!r.ok) return reply(400, false, (r.out || "The name did not save.").trim().split("\n").pop());
      outs.push(f); continue;
    }
    const r = await runKidnet(["iot", "set", cam.ip, f, String(v)]);
    if (!r.ok) return reply(400, false, (r.out || "That did not save.").trim().split("\n").pop());
    outs.push(f);
  }
  return reply(200, true, `Saved for ${cam.name}. It takes effect within a minute.`);
}

// One line on how the camera's own detection is reaching Genkan.
function motionLine(r) {
  if (!r.motion_alerts && !r.record_motion) return "";
  const m = motionStatus(r.id), ago = t => { const s = Math.round((Date.now() - t) / 1000); return s < 90 ? `${s} s ago` : s < 5400 ? `${Math.round(s / 60)} min ago` : `${Math.round(s / 3600)} h ago`; };
  const t = !m ? "Connecting to the camera's motion detection..."
    : m.error && (!m.lastPull || m.errorAt > m.lastPull) ? `Not hearing from the camera's motion detection: ${esc(m.error)}. Trying again.`
    : `Listening to the camera's motion detection${m.lastPull ? ` (last checked ${ago(m.lastPull)})` : ""}. ${m.lastEvent ? `Last thing it reported: ${esc(m.what)}, ${ago(m.lastEvent)}.` : "Nothing reported yet."}`;
  return `<p class="sub" data-motion-status="${r.id}">${t}</p>`;
}

export async function cameraSettingsPage(q) {
  if (DEMO) return `<div class="card flat"><h2>Camera settings</h2><p class="sub">This is the demo, so there are no cameras to set up.</p></div>`;
  const rows = await q(`SELECT d.id, coalesce(d.label, d.hostname, 'camera '||d.id) AS name, coalesce(d.label, d.hostname, '') AS label, h.bark_alerts, h.bark_sensitivity,
                               h.bark_minutes, h.bark_per_minute, h.bark_repeat_min, h.bark_bout_gap_min, h.bark_urgent,
                               h.motion_alerts, h.motion_kinds, h.motion_cooldown_min, h.motion_urgent,
                               h.record_motion, h.record_keep_days, h.record_cloud, h.record_cloud_days,
                               h.alarm_alerts, h.alarm_sensitivity, h.alarm_seconds, h.alarm_repeat_min, h.alarm_urgent,
                               h.cry_alerts, h.cry_sensitivity, h.cry_seconds, h.cry_repeat_min, h.cry_urgent
                          FROM hub_camera_ips h JOIN devices d ON host(d.reserved_ip) = h.ip AND d.is_active ORDER BY 2`).catch(() => []);
  const head = `<div class="card flat"><h2 style="margin-bottom:2px">Camera settings</h2>
    <p class="sub"><a href="/cameras">&larr; Back to the cameras</a>. How each camera alerts you. Sound alerts (barking, an alarm,
      a dog crying) listen to the camera's sound on this box (nothing is recorded or sent anywhere) and score each second.
      Motion alerts come from the camera's own detection, so nothing is analysed here either.</p></div>`;
  if (!rows.length) return head + `<div class="card"><p>No cameras are set up for the hub yet. docs/CAMERAS.md has the steps.</p></div>`;
  const num = (r, f, label, min, max, help) => `<label class="cs"><span>${label}</span>
      <input type="number" inputmode="numeric" min="${min}" max="${max}" name="${f}" value="${esc(r[f])}"><small>${help}</small></label>`;
  const yes = (r, f, label, help) => `<label class="cs cs-row"><input type="checkbox" name="${f}"${r[f] ? " checked" : ""}>
      <span>${label}<small>${help}</small></span></label>`;
  const sens = (r, f = "bark_sensitivity", clear = "only clear barking") => { const v = Number(r[f]); const o = [["0.2", "More sensitive (hears more, more false alarms)"], ["0.3", "Normal"], ["0.5", `Less sensitive (${clear})`]];
    return `<label class="cs"><span>Sensitivity</span><select name="${f}">${o.map(([k, l]) =>
      `<option value="${k}"${Math.abs(v - Number(k)) < 0.01 ? " selected" : ""}>${l}</option>`).join("")}</select></label>`; };
  return head + `<style>.cs{display:block;margin:12px 0}.cs>span{display:block;font-weight:600;margin-bottom:4px}
    .cs small{display:block;color:var(--ink-muted);font-size:13px;font-weight:400;margin-top:3px}
    .cs input[type=number],.cs select{min-height:44px;font-size:16px;padding:6px 10px;border-radius:10px;border:1px solid var(--line);background:var(--surface);color:var(--ink);max-width:100%}
    .cs-row{display:flex;gap:12px;align-items:flex-start}.cs-row input{width:24px;height:24px;margin-top:2px;flex:none}
    .csave{min-height:44px;padding:8px 18px;border-radius:10px}</style>` + rows.map(r => `<form class="card camset" id="set-${r.id}" data-id="${r.id}" onsubmit="return camSave(this)">
    <h3>${esc(r.name)}</h3>
    <label class="cs"><span>Name</span><input type="text" name="label" maxlength="40" value="${esc(r.label)}" autocomplete="off"
      style="min-height:44px;font-size:16px;padding:6px 10px;border-radius:10px;border:1px solid var(--line);background:var(--surface);color:var(--ink);width:100%;max-width:360px">
      <small>What alerts and the camera list call it: "Front door", "Deck", "Dog bed".</small></label>
    <h3 style="margin-top:22px">Bark alerts</h3>
    ${yes(r, "bark_alerts", "Alert me when the dog is barking", "Listens to this camera's sound on this box.")}
    ${sens(r)}
    ${num(r, "bark_minutes", "Barking minutes in a row before the first alert", 1, 30, "1 is quickest. A barking minute has a few seconds of barking in it.")}
    ${num(r, "bark_per_minute", "Barking seconds that make a barking minute", 1, 30, "Lower hears a dog that barks now and then; higher, only one that keeps going.")}
    ${num(r, "bark_repeat_min", "Remind me every (minutes) while it carries on", 0, 240, "0 for no reminders: one alert per bout.")}
    ${num(r, "bark_bout_gap_min", "Quiet minutes that end a bout", 1, 240, "After this long quiet, the next barking is a new bout and alerts again.")}
    ${yes(r, "bark_urgent", "Come through during quiet hours", "Off: held until morning, like other warnings. On: sent as urgent, at any hour.")}
    <h3 style="margin-top:22px">Alarm alerts</h3>
    ${yes(r, "alarm_alerts", "Alert me when an alarm is going off", "A house alarm, a car alarm, a smoke alarm or a siren. Any alarm counts: it cannot tell yours from the neighbour's.")}
    ${sens(r, "alarm_sensitivity", "only a clear alarm")}
    ${num(r, "alarm_seconds", "Alarm seconds in the last 20 before it alerts", 2, 20, "10 lets a car horn go by; a siren in the street that lasts long enough still counts. Lower is quicker.")}
    ${num(r, "alarm_repeat_min", "Remind me every (minutes) while it sounds", 0, 240, "0 for one alert per alarm.")}
    ${yes(r, "alarm_urgent", "Come through during quiet hours", "On by default: an alarm at 3am is the one you want at 3am.")}
    <h3 style="margin-top:22px">Crying alerts</h3>
    ${yes(r, "cry_alerts", "Alert me when the dog is crying or yelping", "A dog that sounds hurt or stuck rather than barking. Checked on one real puppy recording, so tune it to your dog.")}
    ${sens(r, "cry_sensitivity", "only loud crying")}
    ${num(r, "cry_seconds", "Crying seconds in the last 15 before it alerts", 2, 15, "6 by default. A puppy whining in its crate came to 5 at most; one screaming does not stop.")}
    ${num(r, "cry_repeat_min", "Remind me every (minutes) while it carries on", 0, 240, "0 for one alert each time.")}
    ${yes(r, "cry_urgent", "Come through during quiet hours", "On by default.")}
    <h3 style="margin-top:22px">Motion alerts</h3>
    ${motionLine(r)}
    ${yes(r, "motion_alerts", "Alert me when the camera sees movement", "The camera's own motion detection, as in the Tapo app.")}
    <fieldset class="cs" style="border:0;padding:0;margin:12px 0"><legend style="font-weight:600;margin-bottom:4px">What counts</legend>
      ${[["motion", "Any movement"], ["people", "A person"], ["pet", "A pet"], ["vehicle", "A vehicle"]].map(([k, l]) =>
        `<label class="cs-row" style="display:flex;gap:10px;align-items:center;min-height:40px"><input type="checkbox" data-kind="${k}"${String(r.motion_kinds || "").split(",").includes(k) ? " checked" : ""} style="width:22px;height:22px"> ${l}</label>`).join("")}
      <small style="display:block;color:var(--ink-muted);font-size:13px">Person, pet and vehicle need the camera's own smart detection switched on in the Tapo app.</small></fieldset>
    ${num(r, "motion_cooldown_min", "After an alert, quiet for (minutes)", 1, 240, "So a busy room is one alert, not dozens.")}
    ${yes(r, "motion_urgent", "Motion comes through during quiet hours", "Off: held until morning. On: sent as urgent, at any hour.")}
    <h3 style="margin-top:22px">Recording</h3>
    ${yes(r, "record_motion", "Record when the camera sees movement", "What counts is the same as for motion alerts, above. Each clip starts 20 seconds before the movement and runs until a minute after it stops. Recorded in 720p.")}
    ${num(r, "record_keep_days", "Keep clips on this box for (days)", 1, 60, "Older clips are deleted from this box. Going away for a month? Set 30 or more.")}
    ${yes(r, "record_cloud", "Also send each clip to the cloud as it records", cloudReady()
      ? "Every few seconds, encrypted on this box first, so a stolen or smashed camera has already sent all but its last moments. Only the key you keep can open them."
      : "Not set up on this box yet (the cloud store and key go in secrets.env; docs/CAMERAS.md, \"Recording\"). Until then clips stay on this box.")}
    ${num(r, "record_cloud_days", "Keep the cloud copy for (days)", 1, 365, "On its own clock: it can outlast the box's copy, or go sooner.")}
    <button type="submit" class="csave">Save</button>
  </form>`).join("") + `<script>
  async function camSave(f){var id=+f.dataset.id,set={};
    f.querySelectorAll('input,select').forEach(function(el){if(!el.name)return;set[el.name]=el.type==='checkbox'?(el.checked?'yes':'no'):String(el.value).trim();});
    if(set.label==='')delete set.label;
    var kinds=[];f.querySelectorAll('input[data-kind]').forEach(function(el){if(el.checked)kinds.push(el.dataset.kind);});
    if(kinds.length)set.motion_kinds=kinds.join(',');
    say('Saving...');var r=await post('/api/camera-settings',{id:id,set:set});say((r.j&&r.j.out)||(r.r.ok?'Saved.':'That did not save.'));return false;}
  </script>`;
}

// ---- the low-latency live view: go2rtc's MSE over a WebSocket ---------------
// GET /cameras/<id>/ws?q=sd|hd, upgraded to a WebSocket and joined, byte for
// byte, to go2rtc's own /api/ws, with go2rtc's password added here. The page
// asks it for MSE: fragmented MP4 a few hundred milliseconds long each, fed
// into the browser's MediaSource, which (unlike a plain MP4 download) can sit
// on the newest frame. Tim, 2026-11-17: the plain view lagged seconds behind
// the Tapo app. The frames are passed through and never stored.
//
// A WebSocket is not covered by the same-origin rules a page gets, so any web
// page could open one to this address in a parent's browser and read the
// camera (cross-site WebSocket hijacking). The Origin must be this dashboard.
export async function cameraWsUpgrade(q, req, socket, hostAllowed) {
  const no = (code, why) => { try { socket.end(`HTTP/1.1 ${code} ${why}\r\nConnection: close\r\nContent-Length: 0\r\n\r\n`); } catch {} };
  const m = /^\/cameras\/(\d{1,9})\/ws(?:\?q=(sd|hd))?$/.exec(req.url || "");
  if (!m) return no(404, "Not Found");
  if (DEMO) return no(404, "Not Found");
  if (hostAllowed && !hostAllowed(req.headers.host)) return no(421, "Misdirected Request");
  let origin = "";
  try { origin = new URL(req.headers.origin || "").host; } catch {}
  if (!origin || origin !== req.headers.host) return no(403, "Forbidden");
  const cam = (await cameraList(q)).find(c => c.id === Number(m[1]));
  if (!cam) return no(404, "Not Found");
  if ((viewers.get(cam.id) || 0) >= MAX_VIEWERS) return no(429, "Too Many Requests");
  viewers.set(cam.id, (viewers.get(cam.id) || 0) + 1);
  let counted = true;
  const release = () => { if (counted) { counted = false; viewers.set(cam.id, Math.max(0, (viewers.get(cam.id) || 1) - 1)); } };
  socket.on("close", release);
  const src = streamName(cam.id) + (m[2] === "hd" ? "" : "_sd");
  const headers = { connection: "Upgrade", upgrade: "websocket", "sec-websocket-version": req.headers["sec-websocket-version"] || "13",
                    "sec-websocket-key": req.headers["sec-websocket-key"] || "", host: `${GO2RTC.hostname}:${GO2RTC.port || 80}` };
  if (GO2RTC_PASS) headers.authorization = "Basic " + Buffer.from(`${GO2RTC_USER}:${GO2RTC_PASS}`).toString("base64");
  const up = request({ host: GO2RTC.hostname, port: GO2RTC.port || 80, path: `/api/ws?src=${src}`, method: "GET", headers });
  up.on("upgrade", (r, upSocket, upHead) => {
    let reply = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n";
    if (r.headers["sec-websocket-accept"]) reply += `Sec-WebSocket-Accept: ${r.headers["sec-websocket-accept"]}\r\n`;
    socket.write(reply + "\r\n");
    if (upHead && upHead.length) socket.write(upHead);
    upSocket.pipe(socket); socket.pipe(upSocket);
    const end = () => { upSocket.destroy(); socket.destroy(); release(); };
    upSocket.on("close", end); socket.on("close", end); upSocket.on("error", end); socket.on("error", end);
  });
  up.on("response", r => { r.resume(); release(); no(502, "Bad Gateway"); });
  up.on("error", () => { release(); no(502, "Bad Gateway"); });
  up.end();
}


// ---- Motion alerts: the camera's own detection, over ONVIF events ------------
// A camera with motion_alerts on (Camera settings, or `genkan iot set <camera>
// motion_alerts yes`) is asked "anything new?" with an ONVIF PullPoint
// subscription: the camera does the detecting, so this costs the box next to
// nothing and needs no video at all. Each detector reports as a SimpleItem
// Is<Kind> = true|false (IsMotion, IsPeople, and a Tapo's own IsPet,
// IsVehicle...). When one the parent chose turns true, one 'motion' alert,
// then nothing from that camera for motion_cooldown_min. Runs in the
// dashboard, which already holds the cameras' logins; nothing is recorded.
const KIND_WORDS = { motion: "movement", people: "a person", pet: "a pet", vehicle: "a vehicle",
  tamper: "someone tampering with it", intrusion: "something entering its watched area", linecross: "something crossing its line" };

// Every detector that is on in a PullMessages reply: [{ kind, on }].
export function eventKinds(xml) {
  const out = [];
  for (const n of String(xml).matchAll(/<(?:\w+:)?NotificationMessage>([\s\S]*?)<\/(?:\w+:)?NotificationMessage>/g)) {
    const data = (n[1].match(/<(?:\w+:)?Data>([\s\S]*?)<\/(?:\w+:)?Data>/) || [])[1] || "";
    for (const m of data.matchAll(/SimpleItem\s+Name="Is([A-Za-z]+)"\s+Value="(true|false)"/g))
      out.push({ kind: m[1].toLowerCase(), on: m[2] === "true" });
  }
  return out;
}

const motionLoops = new Map();   // camera id -> { conf, stop: boolean }
// What each camera's event subscription last did, for the settings page and
// for finding out why nothing is happening: { since, lastPull, lastEvent, what, error }.
const motionSeen = new Map();
export const motionStatus = id => motionSeen.get(Number(id)) || null;
const sleepMs = ms => new Promise(r => setTimeout(r, ms));
// How long each "anything new?" waits at the camera. A Tapo C2xx hangs up on
// any wait past about 10 seconds (measured on the real camera, 2026-11-17:
// PT5S answered in 6 s, PT8S and longer were cut off at 10.5 s), so 5.
const PULL_S = Math.max(1, Number(process.env.GENKAN_MOTION_PULL_S || 5));
const RETRY_MS = Math.max(200, Number(process.env.GENKAN_MOTION_RETRY_MS || 30000));

async function motionLoop(q, id, state) {
  let lastAlert = 0;
  // What each detector last said, for recording: a clip runs from a detector
  // turning on until it turns off (plus the recorder's minute after). One
  // that says "on" and then nothing for ten minutes is taken as stuck.
  const now = new Map(); let lastOn = 0;
  while (!state.stop) {
    const cam = state.conf, login = cameraLogin(cam.mac);
    let sub = null;
    try {
      if (!login) throw new Error("no login");
      const created = await soap(cam.ip, "/onvif/service", login,
        `<tev:CreatePullPointSubscription><tev:InitialTerminationTime>PT10M</tev:InitialTerminationTime></tev:CreatePullPointSubscription>`, 8000);
      const addr = (created.match(/<(?:\w+:)?Address>([^<]+)</) || [])[1];
      // Its path only, always on the camera's own address: a camera cannot
      // point the dashboard somewhere else.
      sub = { path: pathOf(addr, ""), addr: String(addr || "").replace(/[<>&"']/g, "") };
      if (!sub.path) throw new Error("the camera gave no subscription");
      motionSeen.set(id, { ...(motionSeen.get(id) || {}), since: Date.now(), error: "" });
      const head = action => `<a:To s:mustUnderstand="1">${sub.addr}</a:To><a:Action>${action}</a:Action>`;
      let renewAt = Date.now() + 5 * 60000;
      while (!state.stop && motionLoops.get(id) === state) {
        if (Date.now() > renewAt) {
          await soap(cam.ip, sub.path, login, `<wsnt:Renew><wsnt:TerminationTime>PT10M</wsnt:TerminationTime></wsnt:Renew>`, 8000,
                     head("http://docs.oasis-open.org/wsn/bw-2/SubscriptionManager/RenewRequest"));
          renewAt = Date.now() + 5 * 60000;
        }
        const xml = await soap(cam.ip, sub.path, login,
          `<tev:PullMessages><tev:Timeout>PT${PULL_S}S</tev:Timeout><tev:MessageLimit>20</tev:MessageLimit></tev:PullMessages>`,
          (PULL_S + 10) * 1000, head("http://www.onvif.org/ver10/events/wsdl/PullPointSubscription/PullMessagesRequest"));
        const c = state.conf;
        const want = new Set(String(c.motion_kinds || "motion,people").split(","));
        const evs = eventKinds(xml), seen = evs.filter(e => e.on && want.has(e.kind));
        const ms = motionSeen.get(id) || {}; ms.lastPull = Date.now();
        if (evs.length) { ms.lastEvent = Date.now(); ms.what = evs.map(e => e.kind + (e.on ? " on" : " off")).join(", "); }
        motionSeen.set(id, ms);
        for (const e of evs) now.set(e.kind, e.on);
        if (seen.length) lastOn = Date.now();
        const onKinds = [...want].filter(k => now.get(k));
        if (c.record_motion) recordMotion(id, onKinds.length > 0 && Date.now() - lastOn < 10 * 60000,
          KIND_WORDS[onKinds.find(k => k !== "motion") || onKinds[0]] || "movement");
        if (c.motion_alerts && seen.length && Date.now() - lastAlert >= Number(c.motion_cooldown_min || 10) * 60000) {
          lastAlert = Date.now();
          const what = KIND_WORDS[seen.find(e => e.kind !== "motion")?.kind || seen[0].kind] || "movement";
          const at = new Date().toLocaleTimeString("en-NZ", { hour: "2-digit", minute: "2-digit", hour12: false });
          await q("INSERT INTO alerts(severity, category, detail) VALUES ($1, 'motion', $2)",
                  [c.motion_urgent ? "urgent" : "warn", `The ${c.name} saw ${what} at ${at}.`]).catch(() => { lastAlert = 0; });
        }
      }
    } catch (e) { /* the camera restarted, or said no: try again shortly */
      motionSeen.set(id, { ...(motionSeen.get(id) || {}), error: String(e?.message || e).slice(0, 160), errorAt: Date.now() });
    }
    now.clear(); recordMotion(id, false);
    if (sub && login) {
      soap(cam.ip, sub.path, login, `<wsnt:Unsubscribe/>`, 4000, `<a:To s:mustUnderstand="1">${sub.addr}</a:To>`).catch(() => {});
    }
    if (!state.stop) await sleepMs(RETRY_MS);
  }
}

// Start listening, and keep the list of cameras in step with the settings:
// every minute (GENKAN_MOTION_REFRESH_MS for the tests), start a loop for a
// camera switched on, stop one switched off, and hand running loops any
// changed settings. Returns a function that stops everything.
export function startMotionWatch(q) {
  if (DEMO) return () => {};
  let stopped = false;
  const refresh = async () => {
    const rows = await q(`SELECT d.id, coalesce(d.label, d.hostname, 'camera '||d.id) AS name, h.ip, d.mac::text AS mac,
                                 h.motion_alerts, h.motion_kinds, h.motion_cooldown_min, h.motion_urgent, h.record_motion
                            FROM hub_camera_ips h JOIN devices d ON host(d.reserved_ip) = h.ip AND d.is_active
                           WHERE h.motion_alerts OR h.record_motion`).catch(() => null);
    if (!rows) return;
    const want = new Map(rows.map(r => [r.id, r]));
    for (const [id, st] of motionLoops) if (!want.has(id)) { st.stop = true; motionLoops.delete(id); }
    for (const [id, r] of want) {
      const st = motionLoops.get(id);
      if (st) st.conf = r;
      else { const s = { conf: r, stop: false }; motionLoops.set(id, s); motionLoop(q, id, s); }
    }
  };
  refresh();
  const t = setInterval(() => { if (!stopped) refresh(); }, Math.max(200, Number(process.env.GENKAN_MOTION_REFRESH_MS || 60000)));
  return () => { stopped = true; clearInterval(t); for (const [, st] of motionLoops) st.stop = true; motionLoops.clear(); };
}
