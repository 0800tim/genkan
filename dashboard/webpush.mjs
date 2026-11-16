#!/usr/bin/env node
// Web push for Genkan: a phone that installed the dashboard as an app gets
// Genkan's alerts as its own notifications (docs/NOTIFICATIONS.md, "On the
// phone itself"). Node's own crypto, no dependencies, so deploy can install
// this one file beside the other workers.
//
//   node webpush.mjs keys       a VAPID key pair, as lines for secrets.env
//   node webpush.mjs send       one message; everything comes from the
//                               environment (bin/genkan-notify sets it)
//
// What leaves the house: the message, encrypted for that one phone
// (RFC 8291, aes128gcm), to the push service the phone's browser chose
// (Google's for Chrome on Android, Apple's for an iPhone). The push service
// carries it and cannot read it. It learns that this box sent that phone
// something, and when.
//
// A subscription's endpoint is a URL a browser handed us, so it is checked
// before anything is sent to it: https, and one of the real push services.
// Otherwise anyone who could subscribe could make this box POST to any
// address it can reach (the gateway, the database, the house LAN).
import { createECDH, createHash, createSign, createPrivateKey, randomBytes, hkdfSync, createCipheriv } from "node:crypto";
import { request as httpsRequest } from "node:https";
import { request as httpRequest } from "node:http";

const b64u = buf => Buffer.from(buf).toString("base64").replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
const unb64u = s => Buffer.from(String(s).replace(/-/g, "+").replace(/_/g, "/"), "base64");

// The push services browsers use. A test may add one origin of its own.
const PUSH_HOSTS = [/^fcm\.googleapis\.com$/, /^([a-z0-9-]+\.)*push\.services\.mozilla\.com$/,
                    /^web\.push\.apple\.com$/, /^([a-z0-9-]+\.)*notify\.windows\.com$/];
export function endpointOk(endpoint) {
  let u; try { u = new URL(String(endpoint)); } catch { return false; }
  const test = process.env.GENKAN_WEBPUSH_TEST_ORIGIN;
  if (test && u.origin === test) return true;
  return u.protocol === "https:" && !u.username && !u.password && (!u.port || u.port === "443") &&
         PUSH_HOSTS.some(re => re.test(u.hostname)) && String(endpoint).length <= 1024;
}

// A browser's subscription keys: p256dh is an uncompressed P-256 point (65
// bytes) that is really on the curve (65 bytes of anything starting 0x04 is
// not enough: encrypting to it would fail on every alert), auth a 16-byte
// secret.
export function keysOk(p256dh, auth) {
  try {
    const p = unb64u(p256dh), a = unb64u(auth);
    if (p.length !== 65 || p[0] !== 4 || a.length !== 16) return false;
    const e = createECDH("prime256v1"); e.generateKeys(); e.computeSecret(p);
    return true;
  } catch { return false; }
}

export function makeKeys() {
  const e = createECDH("prime256v1"); e.generateKeys();
  return { publicKey: b64u(e.getPublicKey()), privateKey: b64u(e.getPrivateKey()) };
}

// RFC 8291 + RFC 8188: one record, aes128gcm.
export function encrypt(payload, p256dh, auth) {
  const uaPublic = unb64u(p256dh), authSecret = unb64u(auth);
  const as = createECDH("prime256v1"); as.generateKeys();
  const asPublic = as.getPublicKey();
  const shared = as.computeSecret(uaPublic);
  const keyInfo = Buffer.concat([Buffer.from("WebPush: info\0"), uaPublic, asPublic]);
  const ikm = Buffer.from(hkdfSync("sha256", shared, authSecret, keyInfo, 32));
  const salt = randomBytes(16);
  const cek = Buffer.from(hkdfSync("sha256", ikm, salt, Buffer.from("Content-Encoding: aes128gcm\0"), 16));
  const nonce = Buffer.from(hkdfSync("sha256", ikm, salt, Buffer.from("Content-Encoding: nonce\0"), 12));
  const c = createCipheriv("aes-128-gcm", cek, nonce);
  const body = Buffer.concat([c.update(Buffer.concat([Buffer.from(payload), Buffer.from([2])])), c.final(), c.getAuthTag()]);
  const rs = Buffer.alloc(4); rs.writeUInt32BE(4096);
  return Buffer.concat([salt, rs, Buffer.from([asPublic.length]), asPublic, body]);
}

// VAPID (RFC 8292): a short-lived ES256 token naming this box's key, for the
// push service's origin only.
export function vapidHeader(endpoint, publicKey, privateKey, subject, now = Math.floor(Date.now() / 1000)) {
  const pub = unb64u(publicKey);
  const jwk = { kty: "EC", crv: "P-256", d: privateKey, x: b64u(pub.subarray(1, 33)), y: b64u(pub.subarray(33, 65)) };
  const head = b64u(JSON.stringify({ typ: "JWT", alg: "ES256" }));
  const claims = b64u(JSON.stringify({ aud: new URL(endpoint).origin, exp: now + 12 * 3600, sub: subject }));
  const s = createSign("SHA256"); s.update(`${head}.${claims}`);
  const sig = s.sign({ key: createPrivateKey({ key: jwk, format: "jwk" }), dsaEncoding: "ieee-p1363" });
  return `vapid t=${head}.${claims}.${b64u(sig)}, k=${publicKey}`;
}

// One message to one phone. Resolves to { status } or rejects with a message
// that never contains the endpoint (it is as good as a password).
export function send({ endpoint, p256dh, auth, payload, urgent, publicKey, privateKey, subject, timeout = 10000 }) {
  if (!endpointOk(endpoint)) return Promise.reject(new Error("that subscription is not a push service Genkan recognises"));
  if (!keysOk(p256dh, auth)) return Promise.reject(new Error("that subscription's keys are not valid"));
  if (!publicKey || !privateKey) return Promise.reject(new Error("web push is not set up: GENKAN_VAPID_PUBLIC and _PRIVATE are missing"));
  // Anything that throws from here on (a bad VAPID key, say) is a refusal
  // with a reason, never a stack trace in the notifier's log.
  let body, req;
  try {
    body = encrypt(payload, p256dh, auth);
    const u = new URL(endpoint);
    req = (u.protocol === "https:" ? httpsRequest : httpRequest)({
      hostname: u.hostname, port: u.port || undefined, path: u.pathname + u.search, method: "POST", timeout,
      headers: { "content-type": "application/octet-stream", "content-encoding": "aes128gcm", "content-length": body.length,
                 ttl: "86400", urgency: urgent ? "high" : "normal",
                 authorization: vapidHeader(endpoint, publicKey, privateKey, subject || "https://genkan.nz") } });
  } catch { return Promise.reject(new Error("the message could not be prepared (are GENKAN_VAPID_PUBLIC and _PRIVATE a pair?)")); }
  return new Promise((resolve, reject) => {
    req.on("response", r => { r.resume(); resolve({ status: r.statusCode }); });
    req.on("timeout", () => req.destroy(new Error("the push service did not answer")));
    req.on("error", e => reject(new Error(/did not answer/.test(e.message) ? e.message : "the push service could not be reached")));
    req.end(body);
  });
}

// ---- the command line -------------------------------------------------------
if (import.meta.url === `file://${process.argv[1]}`) {
  const cmd = process.argv[2];
  if (cmd === "keys") {
    const k = makeKeys();
    console.log(`# Web push for the dashboard app (docs/NOTIFICATIONS.md). Add to secrets.env:`);
    console.log(`GENKAN_VAPID_PUBLIC=${k.publicKey}`);
    console.log(`GENKAN_VAPID_PRIVATE=${k.privateKey}`);
    console.log(`GENKAN_VAPID_SUBJECT=https://genkan.nz`);
  } else if (cmd === "send") {
    // From bin/genkan-notify: N_ENDPOINT, N_P256DH, N_AUTH, N_TITLE, N_BODY,
    // N_SEVERITY, N_CATEGORY, N_URL. Prints one line: OK <status> or ERR <status> <why>.
    const e = process.env;
    const payload = JSON.stringify({ title: e.N_TITLE || "Genkan", body: e.N_BODY || "", tag: e.N_CATEGORY || "genkan",
                                     url: e.N_URL || "/", severity: e.N_SEVERITY || "warn" }).slice(0, 3000);
    send({ endpoint: e.N_ENDPOINT, p256dh: e.N_P256DH, auth: e.N_AUTH, payload, urgent: e.N_SEVERITY === "urgent",
           publicKey: e.GENKAN_VAPID_PUBLIC, privateKey: e.GENKAN_VAPID_PRIVATE, subject: e.GENKAN_VAPID_SUBJECT,
           timeout: Number(e.N_TIMEOUT || 10) * 1000 })
      .then(({ status }) => {
        if (status >= 200 && status < 300) { console.log(`OK ${status} sent`); process.exit(0); }
        console.log(status === 404 || status === 410 ? `GONE ${status} the phone has unsubscribed`
                                                     : `ERR ${status} the push service refused it`);
        process.exit(1);
      })
      .catch(err => { console.log(`ERR 0 ${err.message}`); process.exit(1); });
  } else {
    console.log("usage: webpush.mjs keys | send");
    process.exit(2);
  }
}
