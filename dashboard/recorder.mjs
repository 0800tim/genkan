// Recording on motion (docs/CAMERAS.md "Recording", DECISIONS.md).
//
// A camera with record_motion on is recorded in short pieces into a buffer in
// memory (a tmpfs under XDG_RUNTIME_DIR), never onto the disk. While the
// camera's own detection says something it was told to watch for is there
// (motion_kinds), the pieces are kept: the ones from just before (so a clip
// starts before the person walks in), everything while it lasts, and a minute
// after. Everything else is dropped from the buffer within half a minute.
//
// Kept pieces go to GENKAN_RECORDINGS_DIR/<camera>/<clip>.parts/ and, when the
// clip ends, are joined into <clip>.mp4. With record_cloud on, each piece is
// encrypted on this box (age, to a key whose private half the parent keeps)
// and sent to an S3-compatible store (Cloudflare R2) the moment it is
// written, so a camera smashed or stolen mid-clip has already sent all but its
// last few seconds. The store sees only ciphertext.
//
// The video comes from go2rtc's 720p stream, the one the bark listener already
// holds open, so recording opens no extra connection to the camera. The
// stream is piped into ffmpeg's stdin, so go2rtc's password is never on a
// command line where another process could read it.
import { spawn } from "node:child_process";
import { request as httpRequest } from "node:http";
import { request as httpsRequest } from "node:https";
import { createHash, createHmac } from "node:crypto";
import { mkdirSync, readdirSync, statSync, renameSync, copyFileSync, unlinkSync, rmSync, readFileSync, writeFileSync,
         existsSync, createReadStream } from "node:fs";
import { join } from "node:path";
import { pipeline } from "node:stream";
import { tmpdir } from "node:os";

const DEMO = process.env.GENKAN_DEMO === "1";
const GO2RTC = new URL(process.env.GENKAN_GO2RTC_URL || "http://127.0.0.1:1984");
const GO2RTC_USER = process.env.GENKAN_GO2RTC_USER || "genkan";
const GO2RTC_PASS = process.env.GENKAN_GO2RTC_PASS || "";
export const REC_DIR = process.env.GENKAN_RECORDINGS_DIR || "/var/lib/genkan/recordings";
const SPOOL = process.env.GENKAN_RECORD_SPOOL || join(process.env.XDG_RUNTIME_DIR || tmpdir(), "genkan-spool");
const SEG_S = Math.max(1, Number(process.env.GENKAN_RECORD_SEG_S || 6));     // one piece
const PRE_S = Math.max(0, Number(process.env.GENKAN_RECORD_PRE_S || 20));    // kept from before the motion
const POST_S = Math.max(1, Number(process.env.GENKAN_RECORD_POST_S || 60));  // kept after it stops
const MAX_CLIP_S = 30 * 60;                                                  // a longer one is split
const TICK_MS = Math.max(100, Number(process.env.GENKAN_RECORD_TICK_MS || 1000));
const CLIP_RE = /^\d{8}-\d{6}$/;
const RETRY_MS = Math.max(100, Number(process.env.GENKAN_RECORD_RETRY_MS || 30000));   // a failed upload waits this long
const STALL_MS = Math.max(SEG_S * 4000, 1000 * Number(process.env.GENKAN_RECORD_STALL_S || 30)); // no new piece this long: restart

// ---- the cloud store ---------------------------------------------------------
// All five in secrets.env, or nothing leaves the box. The private half of the
// age key is never needed here: this box only encrypts.
const S3 = {
  endpoint: process.env.GENKAN_RECORD_S3_ENDPOINT || "",
  bucket: process.env.GENKAN_RECORD_S3_BUCKET || "",
  keyId: process.env.GENKAN_RECORD_S3_KEY_ID || "",
  secret: process.env.GENKAN_RECORD_S3_SECRET || "",
  region: process.env.GENKAN_RECORD_S3_REGION || "auto",
  prefix: (process.env.GENKAN_RECORD_S3_PREFIX || "genkan").replace(/[^A-Za-z0-9_.-]/g, ""),
  recipient: process.env.GENKAN_RECORD_AGE_RECIPIENT || "",
};
export const cloudReady = () => !!(S3.endpoint && S3.bucket && S3.keyId && S3.secret && /^age1[0-9a-z]{58}$/.test(S3.recipient));

const sha256 = b => createHash("sha256").update(b).digest("hex");
const hmac = (k, s) => createHmac("sha256", k).update(s).digest();
const enc3986 = s => encodeURIComponent(s).replace(/[!'()*]/g, c => "%" + c.charCodeAt(0).toString(16).toUpperCase());

// One request, signed with AWS Signature Version 4 (which R2 speaks), path style.
export const s3Put = (key, body, cfg = S3, now = new Date()) => s3Request("PUT", key, body, cfg, now);
export const s3Delete = (key, cfg = S3) => s3Request("DELETE", key, Buffer.alloc(0), cfg);
export function s3Request(method, key, body, cfg = S3, now = new Date()) {
  const u = new URL(cfg.endpoint);
  const amz = now.toISOString().replace(/[-:]/g, "").replace(/\.\d+Z$/, "Z"), day = amz.slice(0, 8);
  const path = "/" + enc3986(cfg.bucket) + "/" + key.split("/").map(enc3986).join("/");
  const host = u.host, ph = sha256(body);
  const canon = [method, path, "", `host:${host}`, `x-amz-content-sha256:${ph}`, `x-amz-date:${amz}`, "",
                 "host;x-amz-content-sha256;x-amz-date", ph].join("\n");
  const scope = `${day}/${cfg.region}/s3/aws4_request`;
  const sts = ["AWS4-HMAC-SHA256", amz, scope, sha256(canon)].join("\n");
  const k = hmac(hmac(hmac(hmac("AWS4" + cfg.secret, day), cfg.region), "s3"), "aws4_request");
  const auth = `AWS4-HMAC-SHA256 Credential=${cfg.keyId}/${scope}, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=${createHmac("sha256", k).update(sts).digest("hex")}`;
  const req = u.protocol === "https:" ? httpsRequest : httpRequest;
  return new Promise((resolve, reject) => {
    const r = req({ host: u.hostname, port: u.port || (u.protocol === "https:" ? 443 : 80), path, method, timeout: 60000,
      headers: { host, authorization: auth, "x-amz-date": amz, "x-amz-content-sha256": ph,
                 "content-type": "application/octet-stream", "content-length": body.length } },
      res => { let t = ""; res.on("data", c => { if (t.length < 2000) t += c; }); res.on("end", () =>
        res.statusCode >= 200 && res.statusCode < 300 || (method === "DELETE" && res.statusCode === 404)
          ? resolve(res.statusCode) : reject(new Error(`store said ${res.statusCode}`))); });
    r.on("error", reject); r.on("timeout", () => r.destroy(new Error("timeout")));
    r.end(body);
  });
}

function ageEncrypt(file, recipient = S3.recipient) {
  return new Promise((resolve, reject) => {
    const p = spawn("age", ["-r", recipient], { stdio: ["pipe", "pipe", "pipe"] });
    const out = []; let err = "";
    p.stdout.on("data", c => out.push(c)); p.stderr.on("data", c => { err += c; });
    p.on("error", reject);
    p.on("close", code => code === 0 ? resolve(Buffer.concat(out)) : reject(new Error("age: " + err.trim().slice(0, 200))));
    createReadStream(file).on("error", reject).pipe(p.stdin);
  });
}

// Pieces waiting to go up, oldest first: the seconds before an intruder are
// worth more than the ones after. Two at a time; a failure waits and retries
// for as long as the piece is on the box.
// `pending` holds every piece that is queued, going up, or waiting to retry, so
// the minute's prune cannot queue a piece a second time (during an outage that
// used to start a new retry chain every minute for every waiting piece).
const queue = [], held = new Set(), pending = new Set(); let inFlight = 0; const lastCloud = { ok: 0, err: "" };
const requeue = item => { queue.push(item); queue.sort((a, b) => a.file < b.file ? -1 : 1); pump(); };
function enqueue(item) { if (pending.has(item.file)) return; pending.add(item.file); requeue(item); }
function pump() {
  while (inFlight < 2 && queue.length) {
    const it = queue.shift(); inFlight++;
    (async () => {
      try {
        if (!existsSync(it.file)) { pending.delete(it.file); return; }
        const body = await ageEncrypt(it.file);
        await s3Put(it.key, body);
        // Onto the cloud's list first: if the clip was deleted while this piece
        // was going up, the .up mark has nowhere to go, but the piece is in the
        // bucket and must be on the list or nothing will ever delete it.
        cloudNote(it.cam, { k: it.key, t: Date.now(), c: it.clip });
        try { writeFileSync(it.file + ".up", ""); } catch {}
        pending.delete(it.file);
        lastCloud.ok = Date.now(); lastCloud.err = "";
      } catch (e) {
        lastCloud.err = String(e.message || e).slice(0, 200);
        held.add(it.file);
        setTimeout(() => { held.delete(it.file); if (pending.has(it.file)) requeue(it); }, RETRY_MS).unref?.();
      } finally { inFlight--; pump(); }
    })();
  }
}

// The cloud's own list, per camera: every piece that went up, when, and its
// clip. The cloud copies are deleted by their own days (record_cloud_days)
// from this list, so they can outlive the clip on the box, or go sooner.
const cloudIndex = cam => join(REC_DIR, String(Number(cam)), "cloud.jsonl");
function cloudNote(cam, row) { try { writeFileSync(cloudIndex(cam), JSON.stringify(row) + "\n", { flag: "a", mode: 0o600 }); } catch {} }
function cloudRows(cam) {
  try { return readFileSync(cloudIndex(cam), "utf8").split("\n").filter(Boolean).map(l => { try { return JSON.parse(l); } catch { return null; } }).filter(Boolean); }
  catch { return []; }
}
const cloudBusy = new Set();
async function cloudPrune(cam, days, onlyClip = null) {
  if (!cloudReady() || cloudBusy.has(cam)) return;
  cloudBusy.add(cam);
  try {
    const cut = Date.now() - days * 86400000, gone = new Set();
    let n = 0;
    for (const r of cloudRows(cam)) {
      if (!(onlyClip ? r.c === onlyClip : r.t < cut) || n >= 300) continue;
      n++;
      try { await s3Delete(r.k); gone.add(r.k); } catch (e) { lastCloud.err = "deleting: " + String(e.message || e).slice(0, 150); }
    }
    // Uploads go on appending to the list while the deletes above wait on the
    // store, so the list is read again here and only what was deleted leaves
    // it (this part is synchronous, so nothing can slip in between).
    if (gone.size) cloudRewrite(cam, rows => rows.filter(r => !gone.has(r.k)));
  } finally { cloudBusy.delete(cam); }
}
function cloudRewrite(cam, fn) {
  const rows = fn(cloudRows(cam));
  writeFileSync(cloudIndex(cam) + ".tmp", rows.map(r => JSON.stringify(r)).join("\n") + (rows.length ? "\n" : ""), { mode: 0o600 });
  renameSync(cloudIndex(cam) + ".tmp", cloudIndex(cam));
}

const missingMsg = () => `the recordings folder ${REC_DIR} is missing (is its drive plugged in?), so nothing is being kept`;

// ---- one camera ----------------------------------------------------------------
const cams = new Map();   // id -> state
const pad = n => String(n).padStart(2, "0");
const clipId = t => { const d = new Date(t); return `${d.getFullYear()}${pad(d.getMonth() + 1)}${pad(d.getDate())}-${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`; };
const clipTime = id => { const m = /^(\d{4})(\d\d)(\d\d)-(\d\d)(\d\d)(\d\d)$/.exec(id); return m ? new Date(+m[1], m[2] - 1, +m[3], +m[4], +m[5], +m[6]).getTime() : 0; };

function startStream(st) {
  if (st.stopped) return;
  const spool = join(SPOOL, String(st.id));
  mkdirSync(spool, { recursive: true, mode: 0o700 });
  const ff = spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-i", "pipe:0",
    "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "copy", "-c:a", "aac", "-b:a", "64k",
    "-f", "segment", "-segment_time", String(SEG_S), "-reset_timestamps", "1", "-strftime", "1",
    "-segment_format", "mp4", "-segment_format_options", "movflags=+frag_keyframe+empty_moov+default_base_moof",
    join(spool, "seg-%s.mp4")], { stdio: ["pipe", "ignore", "pipe"] });
  let err = ""; ff.stderr.on("data", c => { err = (err + c).slice(-400); });
  ff.stdin.on("error", () => {});
  const src = `cam${Number(st.id)}_sd`;
  const up = httpRequest({ host: GO2RTC.hostname, port: GO2RTC.port || 80, path: `/api/stream.mp4?src=${src}&mp4=flac`, method: "GET",
    headers: GO2RTC_PASS ? { authorization: "Basic " + Buffer.from(`${GO2RTC_USER}:${GO2RTC_PASS}`).toString("base64") } : {} },
    r => { if (r.statusCode !== 200) { st.error = `the stream answered ${r.statusCode}`; r.resume(); ff.stdin.end(); return; }
           st.error = ""; r.pipe(ff.stdin);
           // pipe() ends ffmpeg's input only on a clean end. A hub restarted
           // mid-stream closes without one, and ffmpeg would wait for ever.
           r.on("error", () => {}); r.on("close", () => ff.stdin.end()); });
  up.on("error", e => { st.error = "the camera hub (go2rtc) is not answering"; ff.stdin.end(); });
  up.end();
  st.ff = ff; st.up = up; st.alive = true; st.lastPieceAt = Date.now(); st.lastPiece = "";
  ff.on("error", e => { st.error = e.code === "ENOENT" ? "ffmpeg is not installed" : `ffmpeg would not start (${e.code})`; });
  ff.on("close", () => {
    st.alive = false; st.ff = null; up.destroy();
    if (err && !st.error) st.error = err.trim().split("\n").pop();
    if (!st.stopped) setTimeout(() => startStream(st), 5000).unref();
  });
}

// Called by the motion watch after every reply from the camera: is something
// it should record for there right now, and what.
export function recordMotion(id, active, what = "") {
  const st = cams.get(Number(id)); if (!st) return;
  const now = Date.now(), ev = st.event;
  if (active) {
    if (!ev || (ev.until !== null && now > ev.until) || now - ev.start > MAX_CLIP_S * 1000) {
      if (ev && ev.until === null) ev.until = now;          // a very long one: close it, start the next
      const id2 = clipId(now - PRE_S * 1000);
      st.event = { id: id2, start: now, until: null, what: what || "movement",
                   dir: join(REC_DIR, String(st.id), id2 + ".parts") };
      if (ev && ev.until !== null) st.closing.push(ev);
    } else {
      ev.until = null;
      if (what && what !== "movement") ev.what = what;
    }
  } else if (ev && ev.until === null) ev.until = now + POST_S * 1000;
}

function keepPiece(st, ev, file, name) {
  try {
    if (!existsSync(join(REC_DIR, String(st.id)))) { st.error = missingMsg(); try { unlinkSync(file); } catch {} return; }
    if (!existsSync(ev.dir)) mkdirSync(ev.dir, { mode: 0o700 });
    const to = join(ev.dir, name);
    try { renameSync(file, to); } catch { copyFileSync(file, to); unlinkSync(file); }   // tmpfs to disk
    writeMeta(st, ev);
    if (st.conf.record_cloud && cloudReady()) {
      const day = ev.id.slice(0, 4) + "-" + ev.id.slice(4, 6) + "-" + ev.id.slice(6, 8);
      enqueue({ file: to, cam: st.id, clip: ev.id, key: `${S3.prefix}/${st.id}/${day}/${ev.id}/${name}.age` });
    }
  } catch (e) { st.error = "could not save a recording (" + e.code + ")"; }
}

function writeMeta(st, ev) {
  const parts = existsSync(ev.dir) ? readdirSync(ev.dir).filter(f => /^seg-\d+\.mp4$/.test(f)) : [];
  const meta = { camera: st.id, name: st.conf.name, start: clipTime(ev.id), what: ev.what, pieces: parts.length,
                 cloud: !!(st.conf.record_cloud && cloudReady()) };
  try { writeFileSync(join(REC_DIR, String(st.id), ev.id + ".json"), JSON.stringify(meta)); } catch {}
}

// Join a finished clip's pieces into one file a browser can seek in. Also
// used by prune for a clip whose recorder went away before it was joined (a
// dashboard restart mid-clip, recording switched off mid-clip, or a join that
// failed): `joining` stops a second join of the same clip while one runs, and
// a clip that will not join is left alone after three tries.
const joining = new Set(), joinTries = new Map();
function finalize(st, ev) {
  const key = st.id + "/" + ev.id;
  if (joining.has(key)) return;
  joining.add(key);
  const done = () => joining.delete(key);
  try {
    if (!existsSync(ev.dir)) return done();
    const parts = readdirSync(ev.dir).filter(f => /^seg-\d+\.mp4$/.test(f)).sort();
    if (!parts.length) { rmSync(ev.dir, { recursive: true, force: true }); try { unlinkSync(join(REC_DIR, String(st.id), ev.id + ".json")); } catch {} return done(); }
    joinTries.set(key, (joinTries.get(key) || 0) + 1);
    const list = join(ev.dir, "list.txt"), out = join(REC_DIR, String(st.id), ev.id + ".mp4");
    writeFileSync(list, parts.map(p => `file '${join(ev.dir, p)}'`).join("\n") + "\n");
    const p = spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-f", "concat", "-safe", "0", "-i", list,
                               "-c", "copy", "-movflags", "+faststart", "-f", "mp4", out + ".tmp"], { stdio: "ignore" });
    p.on("error", () => { try { unlinkSync(out + ".tmp"); } catch {} done(); });
    p.on("close", code => { try { joined(st, ev, parts, out, code); } catch {} done(); });
  } catch { done(); }
}
function joined(st, ev, parts, out, code) {
  if (code === 0) {
    renameSync(out + ".tmp", out);
    joinTries.delete(st.id + "/" + ev.id);
    // A still for the list: a moment after the motion began.
    spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-ss", String(PRE_S + 1), "-i", out, "-frames:v", "1",
                     "-vf", "scale=480:-2", "-q:v", "5", join(REC_DIR, String(st.id), ev.id + ".jpg")], { stdio: "ignore" })
      .on("close", c => { if (c !== 0) spawn("ffmpeg", ["-hide_banner", "-loglevel", "error", "-y", "-i", out, "-frames:v", "1",
                     "-vf", "scale=480:-2", "-q:v", "5", join(REC_DIR, String(st.id), ev.id + ".jpg")], { stdio: "ignore" }).on("error", () => {}); })
      .on("error", () => {});
    let end = clipTime(ev.id);
    try { end = Math.round(Number(/seg-(\d+)/.exec(parts.at(-1))[1]) * 1000 + SEG_S * 1000); } catch {}
    try { const m = JSON.parse(readFileSync(join(REC_DIR, String(st.id), ev.id + ".json"), "utf8"));
          m.end = end; m.done = true; writeFileSync(join(REC_DIR, String(st.id), ev.id + ".json"), JSON.stringify(m)); } catch {}
  } else { try { unlinkSync(out + ".tmp"); } catch {} }
}

function tick(st) {
  const spool = join(SPOOL, String(st.id)), now = Date.now();
  let files = [];
  try { files = readdirSync(spool).filter(f => /^seg-\d+\.mp4$/.test(f)).sort(); } catch { return; }
  // The watchdog: ffmpeg running but no new piece for a while means the stream
  // stalled without closing. Stop it; the close handler starts it again.
  if (files.length && files.at(-1) !== st.lastPiece) { st.lastPiece = files.at(-1); st.lastPieceAt = now; }
  if (st.alive && st.ff && now - st.lastPieceAt > STALL_MS) {
    st.error = "the camera's stream stopped; starting it again"; st.lastPieceAt = now; st.ff.kill("SIGKILL");
  }
  const start = f => Number(/seg-(\d+)/.exec(f)[1]) * 1000;
  for (let i = 0; i < files.length; i++) {
    const f = files[i], s = start(f);
    const end = i + 1 < files.length ? start(files[i + 1]) : (st.alive ? null : now);
    if (end === null) break;                                   // still being written
    const evs = [...st.closing, st.event].filter(Boolean);
    const ev = evs.find(e => end >= e.start - PRE_S * 1000 && (e.until === null || s <= e.until));
    if (ev) keepPiece(st, ev, join(spool, f), f);
    else if (end < now - PRE_S * 1000 - 2000) { try { unlinkSync(join(spool, f)); } catch {} }
  }
  // A clip whose minute-after has passed and whose last piece is in: join it.
  const ev = st.event;
  if (ev && ev.until !== null && now > ev.until + SEG_S * 2000 + 2000) { st.closing.push(ev); st.event = null; }
  st.closing = st.closing.filter(e => {
    if (now <= e.until + SEG_S * 2000 + 2000) return true;
    finalize(st, e); return false;
  });
}

// ---- keeping to the days -------------------------------------------------------
// A clip older than its camera's record_keep_days is deleted, with its pieces.
// A clip's pieces stay until each has gone to the cloud (when that is on).
function prune(keepDays, cloudDays = new Map()) {
  let camDirs = [];
  try { camDirs = readdirSync(REC_DIR).filter(d => /^\d{1,9}$/.test(d)); } catch { return; }
  const now = Date.now();
  for (const d of camDirs) try {
    const dir = join(REC_DIR, d), days = keepDays.get(Number(d)) || 14;
    for (const f of readdirSync(dir)) {
      const m = /^(\d{8}-\d{6})(\.mp4|\.json|\.jpg|\.parts)$/.exec(f); if (!m) continue;
      const live = [...cams.values()].some(st => st.event?.id === m[1] || st.closing.some(e => e.id === m[1]));
      if (live) continue;
      if (now - clipTime(m[1]) > days * 86400000) { rmSync(join(dir, f), { recursive: true, force: true }); continue; }
      // Pieces with no joined clip and no recorder working on them: join them.
      if (m[2] === ".parts" && !existsSync(join(dir, m[1] + ".mp4")) && (joinTries.get(Number(d) + "/" + m[1]) || 0) < 3) {
        finalize({ id: Number(d) }, { id: m[1], dir: join(dir, f) });
        continue;
      }
      if (m[2] === ".parts" && existsSync(join(dir, m[1] + ".mp4"))) {
        const p = join(dir, f), pieces = readdirSync(p).filter(x => /^seg-\d+\.mp4$/.test(x));
        let cloud = false; try { cloud = JSON.parse(readFileSync(join(dir, m[1] + ".json"), "utf8")).cloud; } catch {}
        const waiting = cloud ? pieces.filter(x => !existsSync(join(p, x + ".up"))) : [];
        if (!waiting.length) rmSync(p, { recursive: true, force: true });
        else for (const x of waiting) {
          const day = m[1].slice(0, 4) + "-" + m[1].slice(4, 6) + "-" + m[1].slice(6, 8);
          if (cloudReady()) enqueue({ file: join(p, x), cam: Number(d), clip: m[1], key: `${S3.prefix}/${d}/${day}/${m[1]}/${x}.age` });
        }
      }
    }
    cloudPrune(Number(d), cloudDays.get(Number(d)) || 30).catch(() => {});
  } catch {}
}

// A parent deleting one clip: gone from this box now, and from the cloud as
// soon as the store answers (until then it stays on the cloud's list and is
// tried again every minute). A clip still being recorded cannot be deleted.
export async function deleteClip(id, clip) {
  if (!CLIP_RE.test(clip) || !/^\d{1,9}$/.test(String(id))) return { ok: false, out: "No such recording." };
  const cam = Number(id), st = cams.get(cam);
  if (st && (st.event?.id === clip || st.closing.some(e => e.id === clip))) return { ok: false, out: "That clip is still recording. Try again in a minute." };
  const dir = join(REC_DIR, String(cam));
  if (!existsSync(join(dir, clip + ".json")) && !existsSync(join(dir, clip + ".mp4"))) return { ok: false, out: "That recording is not there." };
  for (let i = queue.length - 1; i >= 0; i--) if (queue[i].clip === clip && queue[i].cam === cam) { pending.delete(queue[i].file); queue.splice(i, 1); }
  for (const x of [".mp4", ".json", ".jpg", ".parts", ".mp4.tmp"]) rmSync(join(dir, clip + x), { recursive: true, force: true });
  const inCloud = cloudRows(cam).some(r => r.c === clip);
  // Marked as due first, so the minute's prune deletes whatever this attempt
  // cannot (the store is down, a prune is already running, or the clip has
  // more pieces than one pass deletes).
  if (inCloud) { try { cloudRewrite(cam, rows => rows.map(r => r.c === clip ? { ...r, t: 0 } : r)); } catch {}
                 await cloudPrune(cam, 0, clip).catch(() => {}); }
  const left = cloudRows(cam).some(r => r.c === clip);
  return { ok: true, out: !inCloud ? "Deleted." : left ? "Deleted from this box. The cloud copy will go as soon as the store answers." : "Deleted, here and in the cloud." };
}

// Start and stop recorders to match the settings, every minute (and prune).
export function startRecorder(q) {
  if (DEMO) return () => {};
  let stopped = false;
  const refresh = async () => {
    const rows = await q(`SELECT d.id, coalesce(d.label, d.hostname, 'camera '||d.id) AS name,
                                 h.record_motion, h.record_keep_days, h.record_cloud, h.record_cloud_days
                            FROM hub_camera_ips h JOIN devices d ON host(d.reserved_ip) = h.ip AND d.is_active`).catch(() => null);
    if (!rows || stopped) return;
    const want = new Map(rows.filter(r => r.record_motion).map(r => [r.id, r]));
    for (const [id, st] of cams) if (!want.has(id)) { st.stopped = true; st.ff?.kill("SIGTERM"); st.up?.destroy(); clearInterval(st.timer); cams.delete(id); }
    for (const [id, r] of want) {
      const st = cams.get(id);
      if (st) { st.conf = r; continue; }
      const s = { id, conf: r, event: null, closing: [], stopped: false, alive: false, error: "" };
      cams.set(id, s); startStream(s);
      s.timer = setInterval(() => tick(s), TICK_MS); s.timer.unref?.();
    }
    // The recordings folder must already be there. It is often on a drive of
    // its own (an external disk, mounted nofail), and when that drive is not
    // mounted the folder above it is an empty directory on the system disk:
    // creating the folder would quietly fill the system disk instead.
    const folderOk = (() => { try { return statSync(REC_DIR).isDirectory(); } catch { return false; } })();
    for (const st of cams.values()) {
      if (!folderOk) st.error = missingMsg();
      else {
        try { mkdirSync(join(REC_DIR, String(st.id)), { mode: 0o700 }); } catch (e) { if (e.code !== "EEXIST") st.error = `cannot write to ${REC_DIR} (${e.code})`; }
        if (/recordings folder|cannot write|could not save/.test(st.error)) st.error = "";
      }
    }
    prune(new Map(rows.map(r => [r.id, r.record_keep_days])), new Map(rows.map(r => [r.id, r.record_cloud_days])));
  };
  const safeRefresh = () => refresh().catch(e => console.error("recorder:", e?.message || e));
  safeRefresh();
  const t = setInterval(() => { if (!stopped) safeRefresh(); }, Math.max(200, Number(process.env.GENKAN_RECORD_REFRESH_MS || 60000)));
  return () => { stopped = true; clearInterval(t);
    for (const [, st] of cams) { st.stopped = true; st.ff?.kill("SIGTERM"); st.up?.destroy(); clearInterval(st.timer); } cams.clear(); };
}

// ---- for the page ----------------------------------------------------------------
export function recorderStatus(id) {
  const st = cams.get(Number(id));
  return { on: !!st, recording: !!(st && st.event), error: st?.error || "",
           cloud: { ready: cloudReady(), waiting: pending.size, lastOk: lastCloud.ok, lastErr: lastCloud.err } };
}

export function listRecordings(id, limit = 30, day = null) {
  const dir = join(REC_DIR, String(Number(id)));
  let out = [];
  try {
    for (const f of readdirSync(dir)) {
      const m = /^(\d{8}-\d{6})\.json$/.exec(f); if (!m) continue;
      if (day && !m[1].startsWith(day)) continue;
      let meta = {}; try { meta = JSON.parse(readFileSync(join(dir, f), "utf8")); } catch {}
      const file = join(dir, m[1] + ".mp4");
      let size = 0; try { size = statSync(file).size; } catch {}
      const pieces = existsSync(join(dir, m[1] + ".parts")) ? readdirSync(join(dir, m[1] + ".parts")) : [];
      out.push({ id: m[1], start: meta.start || clipTime(m[1]), end: meta.end || 0, what: meta.what || "movement",
                 ready: !!size, size, cloud: !!meta.cloud, thumb: existsSync(join(dir, m[1] + ".jpg")),
                 sent: meta.cloud ? (size && !pieces.length ? meta.pieces : pieces.filter(x => x.endsWith(".up")).length) : 0,
                 pieces: meta.pieces || 0 });
    }
  } catch {}
  return out.sort((a, b) => b.start - a.start).slice(0, limit);
}

// The days that have clips, newest first: [{ day: "20261117", n: 3 }].
export function recordingDays(id) {
  const n = new Map();
  try { for (const f of readdirSync(join(REC_DIR, String(Number(id))))) { const m = /^(\d{8})-\d{6}\.json$/.exec(f); if (m) n.set(m[1], (n.get(m[1]) || 0) + 1); } } catch {}
  return [...n].map(([day, c]) => ({ day, n: c })).sort((a, b) => a.day < b.day ? 1 : -1);
}

// GET /cameras/<id>/rec/<clip>.jpg: the clip's still.
export function serveThumb(req, res, id, clip) {
  const file = join(REC_DIR, String(Number(id)), clip + ".jpg");
  if (!CLIP_RE.test(clip) || !existsSync(file)) { res.writeHead(404, { "content-type": "text/plain" }); return res.end("No picture."); }
  res.writeHead(200, { "content-type": "image/jpeg", "cache-control": "private, max-age=86400", "x-content-type-options": "nosniff" });
  pipeline(createReadStream(file), res, () => {});
}

// GET /cameras/<id>/rec/<clip>.mp4, with Range so the browser can seek.
export function serveRecording(req, res, id, clip) {
  const fail = (c, t) => { res.writeHead(c, { "content-type": "text/plain; charset=utf-8" }); res.end(t); };
  if (!CLIP_RE.test(clip) || !/^\d{1,9}$/.test(String(id))) return fail(404, "No such recording.");
  const file = join(REC_DIR, String(Number(id)), clip + ".mp4");
  let size; try { size = statSync(file).size; } catch { return fail(404, "That recording is not there (it may still be finishing, or past its days)."); }
  const base = { "content-type": "video/mp4", "accept-ranges": "bytes", "cache-control": "private, no-store", "x-content-type-options": "nosniff" };
  const m = /^bytes=(\d*)-(\d*)$/.exec(req.headers.range || "");
  if (m && (m[1] || m[2])) {
    let a = m[1] ? Number(m[1]) : size - Number(m[2]), b = m[1] && m[2] ? Number(m[2]) : size - 1;
    a = Math.max(0, a); b = Math.min(size - 1, b);
    if (a > b) { res.writeHead(416, { "content-range": `bytes */${size}` }); return res.end(); }
    res.writeHead(206, { ...base, "content-range": `bytes ${a}-${b}/${size}`, "content-length": b - a + 1 });
    return pipeline(createReadStream(file, { start: a, end: b }), res, () => {});
  }
  if (/[?&]download\b/.test(req.url || "")) base["content-disposition"] = `attachment; filename="genkan-${Number(id)}-${clip}.mp4"`;
  res.writeHead(200, { ...base, "content-length": size });
  // pipeline, not pipe: a read error (the drive pulled mid-clip) must not
  // crash the dashboard, and a browser seeking away must close the file.
  pipeline(createReadStream(file), res, () => {});
}
