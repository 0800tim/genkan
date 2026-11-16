#!/usr/bin/env bash
# genkan:summary=The dashboard as a phone app: web push encrypted for one phone, sent through a route, and the app's own files.
#
# dashboard/webpush.mjs, dashboard/push.mjs and the 'webpush' route kind in
# bin/genkan-notify (docs/NOTIFICATIONS.md, "On the phone itself"). Nothing is
# sent to anybody: the push service is a stand-in on loopback that decrypts
# what it gets with the stand-in phone's own key.
#
#   1. the message is encrypted so only that phone can read it (RFC 8291), and
#      the VAPID token is signed by this box's key for that service only
#   2. a subscription pointing anywhere but a real push service is refused
#   3. an alert goes through a webpush route, genkan-notify and the sender to
#      the stand-in, which decrypts the title and body
#   4. a phone that unsubscribed (410) is removed and its route switched off
#   5. the dashboard's control signs a phone up as kids_app: the subscription,
#      its route, nothing on the page but the phone's name
#   6. the app's files: the manifest, the service worker (it parses), the icon
#
#   sudo not required. Needs docker, node, curl, python3 and a running
#   postgres container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_webpush_test_$$"; ROLE="genkan_webpush_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
PORT=$(( 27000 + $$ % 3000 )); DP=$((PORT+1)); MOD=$((PORT+2))
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d); PIDS=()
cleanup(){
  for p in "${PIDS[@]}"; do [ "$p" -gt 1 ] 2>/dev/null && { kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; }; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

# A phone: its key pair and auth secret, as a browser would make them, and a
# VAPID key pair for this box.
node --input-type=module -e '
import { createECDH, randomBytes } from "node:crypto"; import { makeKeys } from "'"$R"'/dashboard/webpush.mjs";
const b = x => Buffer.from(x).toString("base64url");
const ua = createECDH("prime256v1"); ua.generateKeys(); const v = makeKeys();
console.log(JSON.stringify({ priv: b(ua.getPrivateKey()), pub: b(ua.getPublicKey()), auth: b(randomBytes(16)), vpub: v.publicKey, vpriv: v.privateKey }));' > "$WORK/keys.json"
J(){ python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]])' "$WORK/keys.json" "$1"; }
export GENKAN_VAPID_PUBLIC="$(J vpub)" GENKAN_VAPID_PRIVATE="$(J vpriv)" GENKAN_VAPID_SUBJECT="https://genkan.nz"
export GENKAN_WEBPUSH_TEST_ORIGIN="http://127.0.0.1:$PORT"
ENDPOINT="http://127.0.0.1:$PORT/push/phone-one"

# The stand-in push service: checks VAPID, decrypts with the phone's own key,
# writes down what the phone would have shown. /push/gone answers 410.
cat > "$WORK/pushsvc.mjs" <<'EOS'
import { createServer } from "node:http";
import { createECDH, hkdfSync, createDecipheriv, createVerify, createPublicKey } from "node:crypto";
import { appendFileSync } from "node:fs";
const [port, priv, auth, vpub, log] = process.argv.slice(2);
const ub = s => Buffer.from(s, "base64url");
const ua = createECDH("prime256v1"); ua.setPrivateKey(ub(priv));
createServer((req, res) => {
  const chunks = []; req.on("data", c => chunks.push(c)); req.on("end", () => {
    const body = Buffer.concat(chunks), rec = { path: req.url };
    try {
      const m = /^vapid t=([^,]+), k=(.+)$/.exec(req.headers.authorization || "");
      const [h, c, s] = m[1].split("."); const k = ub(m[2]);
      const key = createPublicKey({ key: { kty: "EC", crv: "P-256", x: k.subarray(1, 33).toString("base64url"), y: k.subarray(33).toString("base64url") }, format: "jwk" });
      const v = createVerify("SHA256"); v.update(h + "." + c);
      rec.vapid = v.verify({ key, dsaEncoding: "ieee-p1363" }, ub(s)) && m[2] === vpub;
      rec.aud = JSON.parse(ub(c).toString()).aud;
      rec.enc = req.headers["content-encoding"]; rec.ttl = req.headers.ttl; rec.urgency = req.headers.urgency;
      const salt = body.subarray(0, 16), idl = body[20], asPub = body.subarray(21, 21 + idl), ct = body.subarray(21 + idl);
      const ikm = Buffer.from(hkdfSync("sha256", ua.computeSecret(asPub), ub(auth), Buffer.concat([Buffer.from("WebPush: info\0"), ua.getPublicKey(), asPub]), 32));
      const d = createDecipheriv("aes-128-gcm", Buffer.from(hkdfSync("sha256", ikm, salt, Buffer.from("Content-Encoding: aes128gcm\0"), 16)),
                                 Buffer.from(hkdfSync("sha256", ikm, salt, Buffer.from("Content-Encoding: nonce\0"), 12)));
      d.setAuthTag(ct.subarray(ct.length - 16));
      const pt = Buffer.concat([d.update(ct.subarray(0, ct.length - 16)), d.final()]);
      rec.msg = JSON.parse(pt.subarray(0, pt.length - 1).toString());
    } catch (e) { rec.error = String(e.message); }
    appendFileSync(log, JSON.stringify(rec) + "\n");
    res.writeHead(req.url.includes("gone") ? 410 : 201); res.end();
  });
}).listen(Number(port), "127.0.0.1");
EOS
node "$WORK/pushsvc.mjs" "$PORT" "$(J priv)" "$(J auth)" "$GENKAN_VAPID_PUBLIC" "$WORK/push.log" & PIDS+=($!)
for _ in $(seq 1 30); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.2; done
last(){ tail -1 "$WORK/push.log" 2>/dev/null; }
field(){ last | python3 -c 'import json,sys; d=json.loads(sys.stdin.read() or "{}"); v=d
for k in sys.argv[1].split("."): v=(v or {}).get(k) if isinstance(v,dict) else None
print(v)' "$1"; }

echo "== 1. encrypted for one phone, signed by this box =="
N_ENDPOINT="$ENDPOINT" N_P256DH="$(J pub)" N_AUTH="$(J auth)" N_TITLE="Genkan: the dog has been barking" N_BODY="Main area, since 21:04." \
  N_SEVERITY=warn N_CATEGORY=bark node "$R/dashboard/webpush.mjs" send > "$WORK/out" 2>&1
grep -q '^OK 201' "$WORK/out" && ok "the sender delivers and says so" || bad "send: $(cat "$WORK/out")"
[ "$(field msg.title)" = "Genkan: the dog has been barking" ] && [ "$(field msg.body)" = "Main area, since 21:04." ] \
  && ok "the phone, and only the phone, can decrypt the title and body" || bad "decrypted: $(last)"
[ "$(field vapid)" = True ] && [ "$(field aud)" = "http://127.0.0.1:$PORT" ] && ok "the VAPID token is this box's key, for this push service only" || bad "vapid: $(last)"
[ "$(field enc)" = aes128gcm ] && [ "$(field ttl)" = 86400 ] && [ "$(field urgency)" = normal ] && ok "aes128gcm, a day's TTL, normal urgency for a warning" || bad "headers: $(last)"
N_ENDPOINT="$ENDPOINT" N_P256DH="$(J pub)" N_AUTH="$(J auth)" N_TITLE=t N_BODY=b N_SEVERITY=urgent node "$R/dashboard/webpush.mjs" send >/dev/null 2>&1
[ "$(field urgency)" = high ] && ok "and high urgency for an urgent alert" || bad "urgent: $(last)"
grep -q "phone-one" "$WORK/out" && bad "the sender printed the endpoint" || ok "the sender never prints the endpoint"

echo "== 2. only a real push service =="
chk(){ GENKAN_WEBPUSH_TEST_ORIGIN= node --input-type=module -e 'import { endpointOk } from "'"$R"'/dashboard/webpush.mjs"; console.log(endpointOk(process.argv[1]))' "$1"; }
[ "$(chk https://fcm.googleapis.com/fcm/send/abc)" = true ] && [ "$(chk https://web.push.apple.com/QABC)" = true ] \
  && ok "Google's and Apple's push services are accepted" || bad "real push services refused"
for u in "http://127.0.0.1:5432/" "https://evil.example/fcm" "https://fcm.googleapis.com.evil.example/x" "https://user:pw@fcm.googleapis.com/x" "https://fcm.googleapis.com:8443/x" "http://fcm.googleapis.com/x"; do
  [ "$(chk "$u")" = false ] || { bad "accepted: $u"; continue; }
done
ok "loopback, another host, a lookalike, a login, another port and plain http are all refused"
GENKAN_WEBPUSH_TEST_ORIGIN= N_ENDPOINT="http://127.0.0.1:$PORT/push/x" N_P256DH="$(J pub)" N_AUTH="$(J auth)" node "$R/dashboard/webpush.mjs" send > "$WORK/out" 2>&1
grep -q "not a push service" "$WORK/out" && ok "and the sender itself refuses one, whatever the database holds" || bad "sender to loopback: $(cat "$WORK/out")"

echo "== 3 and 4. through a route, and a phone that has gone =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
sid=$(sql "INSERT INTO push_subscriptions(endpoint,p256dh,auth,label) VALUES ('$ENDPOINT','$(J pub)','$(J auth)','Test phone') RETURNING id" | head -1)
sql "INSERT INTO notify_routes(name,kind,target,min_severity,categories) VALUES ('phone-$sid','webpush','webpush:$sid','warn','{}')" >/dev/null
sql "INSERT INTO alerts(severity,category,detail) VALUES ('warn','bark','The Main area has heard a dog barking.')" >/dev/null
notify(){ GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG" GENKAN_WEBPUSH="$R/dashboard/webpush.mjs" bash "$R/bin/genkan-notify" "$@" 2>&1; }
: > "$WORK/push.log"; notify run > "$WORK/run.out"
case "$(field msg.title)" in *"barking"*) ok "an alert reaches the phone through its webpush route";; *) bad "route send: $(cat "$WORK/run.out" | tail -3) / $(last)";; esac
[ "$(sql "SELECT count(*) FROM notify_sent")" -ge 1 ] && ok "and is recorded as sent, so it never goes twice" || bad "not recorded as sent"
notify add webpush handmade --target "$ENDPOINT" | grep -q "adds its own" && ok "a web push route cannot be made by hand" || bad "a hand-made webpush route was accepted"
sql "UPDATE push_subscriptions SET endpoint='http://127.0.0.1:$PORT/push/gone' WHERE id=$sid" >/dev/null
sql "INSERT INTO alerts(severity,category,detail) VALUES ('warn','bark','again')" >/dev/null
sql "UPDATE notify_log SET ts = ts - interval '10 minutes'" >/dev/null   # past the route's minimum gap
notify run > "$WORK/run.out"
[ "$(sql "SELECT count(*) FROM push_subscriptions WHERE id=$sid")" = 0 ] && [ "$(sql "SELECT enabled FROM notify_routes WHERE target='webpush:$sid'")" = f ] \
  && ok "a phone that has unsubscribed (410) is removed and its route switched off" || bad "gone phone: $(tail -3 "$WORK/run.out")"

echo "== 5. the dashboard signs a phone up =="
cat > "$WORK/mod.mjs" <<EOF
import { createServer } from "node:http";
import { createRequire } from "node:module";
const pg = createRequire("$R/dashboard/server.mjs")("pg");
import { pushApi, pushCard } from "$R/dashboard/push.mjs";
const pool = new pg.Pool({ connectionString: process.env.DBURL });
const q = (t, p) => pool.query(t, p).then(r => r.rows);
createServer(async (req, res) => {
  if (req.method === "POST") { let b = ""; for await (const c of req) b += c;
    try { return await pushApi(q, JSON.parse(b || "{}"), res); } catch (e) { console.error("pushApi:", e.message); res.writeHead(500); return res.end("error: " + e.message); } }
  res.writeHead(200, { "content-type": "text/html" }); res.end(await pushCard(q));
}).listen(Number(process.env.MODPORT), "127.0.0.1");
EOF
( cd "$R/dashboard" && exec env DBURL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" MODPORT=$MOD node "$WORK/mod.mjs" >"$WORK/mod.log" 2>&1 ) & PIDS+=($!)
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$MOD/" && break; sleep 0.2; done
curl -s -o /dev/null "http://127.0.0.1:$MOD/" || { bad "the push module did not start: $(tail -3 "$WORK/mod.log")"; }
api(){ curl -s -w ' %{http_code}' -X POST -d "$1" "http://127.0.0.1:$MOD/"; }
SUB="{\"endpoint\":\"http://127.0.0.1:$PORT/push/phone-two\",\"keys\":{\"p256dh\":\"$(J pub)\",\"auth\":\"$(J auth)\"}}"
r=$(api "{\"action\":\"subscribe\",\"subscription\":$SUB,\"label\":\"Tim phone\"}")
case "$r" in *' 200') ok "a phone signs up, as the dashboard's own database role";; *) bad "subscribe: $r";; esac
nid=$(sql "SELECT id FROM push_subscriptions WHERE label='Tim phone'")
[ "$(sql "SELECT kind||' '||min_severity||' '||quiet_start_min||'-'||quiet_end_min FROM notify_routes WHERE target='webpush:$nid'")" = "webpush warn 1320-420" ] \
  && ok "with its own route: warnings and up, quiet 22:00 to 07:00" || bad "route: $(sql "SELECT * FROM notify_routes WHERE target='webpush:$nid'")"
card=$(curl -s "http://127.0.0.1:$MOD/")
case "$card" in *"Tim phone"*) ok "the page names the phone";; *) bad "the card did not list the phone";; esac
case "$card" in *"phone-two"*|*"$(J auth)"*) bad "the page showed the endpoint or a key";; *) ok "and never shows its endpoint or keys";; esac
case "$(api '{"action":"subscribe","subscription":{"endpoint":"http://10.0.0.1/x","keys":{"p256dh":"x","auth":"y"}},"label":"x"}')" in *' 400') ok "a subscription to anywhere else is refused";; *) bad "a bad endpoint was accepted";; esac
case "$(api "{\"action\":\"subscribe\",\"subscription\":$SUB,\"label\":\"<b>x</b>\"}")" in *' 400') ok "and so is a name with markup in it";; *) bad "a markup label was accepted";; esac
OFFCURVE="BA$(printf '%085d' 0 | tr 0 A)"   # 0x04 then 64 zero bytes: the right length and shape, but no point on the curve
case "$(api "{\"action\":\"subscribe\",\"subscription\":{\"endpoint\":\"http://127.0.0.1:$PORT/push/off\",\"keys\":{\"p256dh\":\"$OFFCURVE\",\"auth\":\"$(J auth)\"}},\"label\":\"Odd phone\"}")" in
  *' 400') ok "and so are keys that are the right shape but not a real key (every alert to them would fail)";; *) bad "an off-curve key was accepted";; esac
r=$(api "{\"action\":\"unsubscribe\",\"endpoint\":\"http://127.0.0.1:$PORT/push/phone-two\"}")
[ "$(sql "SELECT count(*) FROM push_subscriptions WHERE id=$nid")" = 0 ] && [ "$(sql "SELECT count(*) FROM notify_routes WHERE target='webpush:$nid'")" = 0 ] \
  && ok "signing off removes the subscription and its route" || bad "unsubscribe: $r"

echo "== 6. the app's own files =="
KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$DP DASH_TOKEN=genkan-demo \
  QUIZ_DIR="$R/portal/quizzes" GENKAN_HEALTH_FILE="$WORK/h.json" GENKAN_WATCH_FILE="$WORK/w.json" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$DP/" && break; sleep 0.2; done
curl -s "http://127.0.0.1:$DP/manifest.webmanifest" | python3 -c 'import json,sys; d=json.load(sys.stdin); assert d["display"]=="standalone" and d["start_url"]=="/" and any(i["sizes"]=="512x512" for i in d["icons"])' \
  && ok "the manifest makes it an app: standalone, starting at /, with a 512 px icon" || bad "manifest"
curl -s "http://127.0.0.1:$DP/sw.js" > "$WORK/sw.js"; node --check "$WORK/sw.js" 2>/dev/null && grep -q "addEventListener('push'" "$WORK/sw.js" \
  && ok "the service worker parses and handles push" || bad "sw.js"
[ "$(curl -s "http://127.0.0.1:$DP/icons/genkan-512.png" | head -c 8 | od -An -tx1 | tr -d ' \n')" = 89504e470d0a1a0a ] && ok "the icon is a PNG" || bad "icon"
curl -s "http://127.0.0.1:$DP/" | grep -q '<link rel="manifest" href="/manifest.webmanifest">' && ok "every page links the manifest" || bad "no manifest link"
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -d '{"action":"unsubscribe","endpoint":"x"}' "http://127.0.0.1:$DP/api/push")" = 403 ] \
  && ok "the push control is behind the dashboard's token" || bad "the push control answered without the token"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
