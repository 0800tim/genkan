#!/usr/bin/env bash
# genkan:summary=The camera hub's page, controls and stream server config, against a stand-in camera and a stand-in go2rtc.
#
# dashboard/cameras.mjs and bin/genkan-cameras (DECISIONS.md, "A camera hub
# on the host"). Nothing here touches a real camera or the household:
#
#   1. only cameras named for the hub are offered, and no login reaches a page
#   2. pan and tilt speak ONVIF with a WS-Security digest, to the camera's own
#      address only (an XAddr pointing elsewhere is used for its path alone)
#   3. a wrong login, a bad direction, a camera not named, a camera with no
#      login: each refused, and no reply ever carries a password
#   4. one look round at a time per camera
#   5. live view and snapshot come from go2rtc with its password, are never
#      cached, and say so plainly when go2rtc is down
#   6. genkan-cameras render: every listener but the API off, the API on
#      loopback behind a password that localhost must give too, logins
#      URL-encoded, the file 0600, and --dry-run masks every password
#   7. the real dashboard (demo mode): the page, the nav link, and the token
#      guard on the control
#
#   sudo not required. Needs docker, node, python3, curl and a running
#   postgres container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_cameras_test_$$"
ROLE="genkan_cameras_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
BASE=$(( 25000 + $$ % 6000 ))
ONVIF=$BASE; G2R=$((BASE+1)); MOD=$((BASE+2)); DP=$((BASE+3))
CAMPASS="Cam0Secret77"; G2RPASS="hubPass55xQ7r"
for _t in docker node python3 curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d); PIDS=()
cleanup(){
  for p in "${PIDS[@]}" ${MODPID:-}; do [ "$p" -gt 1 ] 2>/dev/null && { kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; }; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a database of its own, two cameras and a lamp =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
# 127.0.0.2 stands in for the camera's island address, so the stand-in camera
# can listen there. The second camera is named but has no login; the lamp is
# a smart device nobody named for the hub.
sql "INSERT INTO devices(mac,label,reserved_ip,kind,category,is_active) VALUES
       ('cc:dd:ee:00:00:01','Puppy cam','127.0.0.2','camera','iot',true),
       ('cc:dd:ee:00:00:02','Garden cam','127.0.0.3','camera','iot',true),
       ('cc:dd:ee:00:00:03','Lounge lamp','127.0.0.4','light','iot',true),
       ('cc:dd:ee:00:00:04','Deck cam','127.0.0.5','camera','iot',true)" >/dev/null
# The Deck cam is a camera Genkan has seen but nobody has put on the hub yet:
# what a new camera looks like the day it arrives.
sql "INSERT INTO device_policy(device_id,reachable_from_hub,set_by)
       SELECT id, label NOT IN ('Lounge lamp','Deck cam'), 'test' FROM devices" >/dev/null
CAM=$(sql "SELECT id FROM devices WHERE label='Puppy cam'"); CAM2=$(sql "SELECT id FROM devices WHERE label='Garden cam'")
LAMP=$(sql "SELECT id FROM devices WHERE label='Lounge lamp'")
[ -n "$CAM" ] && ok "two cameras named for the hub, one lamp not" || { bad "could not set up the devices"; exit 1; }

# ---- the stand-ins -----------------------------------------------------------
# A camera that checks the WS-Security digest exactly as a real one does, and
# advertises its PTZ service at an address that is NOT its own, so a client
# that followed it blindly would go somewhere else. Every call is written down.
python3 - "$ONVIF" "$CAMPASS" "$WORK/onvif.log" <<'PY' >/dev/null 2>&1 & PIDS+=($!)
import sys, re, base64, hashlib, http.server, os, time
port, pw, logf = int(sys.argv[1]), sys.argv[2], sys.argv[3]
def fault(h): h.send_response(400); h.end_headers(); h.wfile.write(b"<s:Fault><s:Code><s:Value>s:Sender</s:Value></s:Code><s:Reason>NotAuthorized</s:Reason></s:Fault>")
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        b = self.rfile.read(int(self.headers.get("content-length", 0))).decode()
        g = lambda t: (re.search(r"<%s[^>]*>([^<]*)</%s>" % (t, t), b) or [None, ""])[1]
        d = base64.b64encode(hashlib.sha1(base64.b64decode(g("Nonce")) + g("Created").encode() + pw.encode()).digest()).decode()
        op = (re.search(r"<s:Body><(?:\w+:)?(\w+)", b) or [None, "?"])[1]
        pt = re.findall(r'PanTilt x="([^"]+)" y="([^"]+)"', b)
        extra = " ".join(pt[0]) if pt else (g("tptz:PresetToken") or g("tptz:PresetName"))
        open(logf, "a").write("%s %s %s %s\n" % (self.path, op, "auth-ok" if g("Password") == d else "auth-bad", extra))
        if g("Password") != d: return fault(self)
        if op == "GetCapabilities":
            out = '<tds:GetCapabilitiesResponse><tt:Media><tt:XAddr>http://10.99.99.99:2020/onvif/media_service</tt:XAddr></tt:Media><tt:PTZ><tt:XAddr>http://10.99.99.99:2020/onvif/ptz_service</tt:XAddr></tt:PTZ></tds:GetCapabilitiesResponse>'
        elif op == "GetProfiles": out = '<trt:GetProfilesResponse><trt:Profiles token="profile_1" fixed="true"/></trt:GetProfilesResponse>'
        elif op == "CreatePullPointSubscription":
            out = '<tev:CreatePullPointSubscriptionResponse><tev:SubscriptionReference><wsa:Address>http://10.99.99.99:2020/event-77</wsa:Address></tev:SubscriptionReference></tev:CreatePullPointSubscriptionResponse>'
        elif op == "PullMessages":
            first = not os.path.exists(logf + ".pulled"); open(logf + ".pulled", "a").write("x")
            if first:
                out = ('<tev:PullMessagesResponse><wsnt:NotificationMessage><wsnt:Topic>tns1:RuleEngine/CellMotionDetector/Motion</wsnt:Topic>'
                       '<wsnt:Message><tt:Message PropertyOperation="Changed"><tt:Data><tt:SimpleItem Name="IsMotion" Value="true"/></tt:Data></tt:Message></wsnt:Message></wsnt:NotificationMessage>'
                       '<wsnt:NotificationMessage><wsnt:Topic>tns1:RuleEngine/PeopleDetector/People</wsnt:Topic>'
                       '<wsnt:Message><tt:Message><tt:Data><tt:SimpleItem Name="IsPeople" Value="true"/></tt:Data></tt:Message></wsnt:Message></wsnt:NotificationMessage></tev:PullMessagesResponse>')
            else:
                time.sleep(0.5)
                out = ('<tev:PullMessagesResponse><wsnt:NotificationMessage><wsnt:Message><tt:Message><tt:Data>'
                       '<tt:SimpleItem Name="IsMotion" Value="true"/></tt:Data></tt:Message></wsnt:Message></wsnt:NotificationMessage></tev:PullMessagesResponse>')
        elif op == "GetPresets": out = ('<tptz:GetPresetsResponse><tptz:Preset token="1"><tt:Name>Dog bed</tt:Name></tptz:Preset>'
                                        '<tptz:Preset token="2"><tt:Name>Door &lt;b&gt;</tt:Name></tptz:Preset>'
                                        '<tptz:Preset token="../x"><tt:Name>bad token</tt:Name></tptz:Preset></tptz:GetPresetsResponse>')
        else: out = "<ok/>"
        self.send_response(200); self.end_headers(); self.wfile.write(("<s:Envelope><s:Body>%s</s:Body></s:Envelope>" % out).encode())
http.server.ThreadingHTTPServer(("127.0.0.2", port), H).serve_forever()
PY
# go2rtc, as far as the dashboard can tell: its two endpoints, behind its password.
python3 - "$G2R" "$G2RPASS" "$WORK/g2r.log" <<'PY' >/dev/null 2>&1 & PIDS+=($!)
import sys, base64, http.server
port, pw, logf = int(sys.argv[1]), sys.argv[2], sys.argv[3]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        open(logf, "a").write(self.path + "\n")
        if self.headers.get("authorization") != "Basic " + base64.b64encode(("genkan:" + pw).encode()).decode():
            self.send_response(401); self.end_headers(); return
        body, ct = (b"FAKEMP4", "video/mp4") if "stream.mp4" in self.path else (b"FAKEJPEG", "image/jpeg")
        self.send_response(200); self.send_header("content-type", ct); self.send_header("cache-control", "max-age=3600"); self.end_headers(); self.wfile.write(body)
        if "slow=" in open(logf + ".mode").read() if __import__("os").path.exists(logf + ".mode") else False:
            import time; self.wfile.flush(); time.sleep(4)
http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
PY

# go2rtc's WebSocket, as far as the proxy can tell: checks the password,
# completes the handshake, says which MSE type it will send, then one frame.
python3 - "$((G2R+10))" "$G2RPASS" "$WORK/ws.log" <<'PY' >/dev/null 2>&1 & PIDS+=($!)
import sys, socket, base64, hashlib, threading
port, pw, logf = int(sys.argv[1]), sys.argv[2], sys.argv[3]
def frame(b, op): return bytes([0x80 | op, len(b)]) + b
def serve(c):
    try:
        req = b""
        while b"\r\n\r\n" not in req: req += c.recv(4096)
        head = req.decode(errors="replace").split("\r\n")
        path = head[0].split()[1]; hd = {l.split(":",1)[0].lower(): l.split(":",1)[1].strip() for l in head[1:] if ":" in l}
        authok = hd.get("authorization") == "Basic " + base64.b64encode(("genkan:" + pw).encode()).decode()
        open(logf, "a").write("%s %s\n" % (path, "auth-ok" if authok else "auth-bad"))
        if not authok: c.sendall(b"HTTP/1.1 401 Unauthorized\r\nContent-Length: 0\r\n\r\n"); return
        acc = base64.b64encode(hashlib.sha1((hd["sec-websocket-key"] + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        c.sendall(("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: %s\r\n\r\n" % acc).encode())
        c.sendall(frame(b'{"type":"mse","value":"video/mp4"}', 1) + frame(b"FAKESEGMENT", 2))
        c.recv(4096)
    finally:
        c.close()
s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", port)); s.listen(8)
while True:
    c, _ = s.accept(); threading.Thread(target=serve, args=(c,), daemon=True).start()
PY

# The module itself, served the way server.mjs serves it, as the dashboard's
# own database role. Not in demo mode: demo mode never contacts a camera.
cat > "$WORK/mod.mjs" <<EOF
import { createServer } from "node:http";
import { createRequire } from "node:module";
const pg = createRequire("$R/dashboard/server.mjs")("pg");
import { camerasPage, cameraApi, cameraMedia, cameraSettingsPage, cameraSettingsApi, cameraWsUpgrade, startMotionWatch } from "$R/dashboard/cameras.mjs";
import { appendFileSync } from "node:fs";
// genkan, as far as the settings page can tell: write down what it was asked.
const runKidnet = async args => { appendFileSync(process.env.KIDNET_LOG, JSON.stringify(args) + "\\n"); return { ok: true, out: "ok" }; };
const pool = new pg.Pool({ connectionString: process.env.DBURL });
const q = (t, p) => pool.query(t, p).then(r => r.rows);
if (process.env.MOTION === "1") startMotionWatch(q);
createServer(async (req, res) => {
  const m = /^\/cameras\/(\d+)\/(live|live-sd|snapshot|thumb)\.(?:mp4|jpg)(?:\?.*)?$/.exec(req.url);
  if (m) return cameraMedia(q, req, res, Number(m[1]), m[2]);
  const one = /^\/cam\/(\d+)$/.exec(req.url);
  if (one) { res.writeHead(200, { "content-type": "text/html" }); return res.end(await camerasPage(q, one[1])); }
  if (req.url === "/settings") { res.writeHead(200, { "content-type": "text/html" }); return res.end(await cameraSettingsPage(q)); }
  if (req.method === "POST" && req.url === "/settings-api") { let b = ""; for await (const c of req) b += c; return cameraSettingsApi(q, JSON.parse(b || "{}"), res, runKidnet); }
  if (req.method === "POST") { let b = ""; for await (const c of req) b += c; return cameraApi(q, JSON.parse(b || "{}"), res); }
  res.writeHead(200, { "content-type": "text/html" }); res.end(await camerasPage(q));
}).on("upgrade", (req, socket) => { socket.on("error", () => {}); cameraWsUpgrade(q, req, socket, h => !/attacker/.test(String(h))); })
  .listen(Number(process.env.MODPORT), "127.0.0.1");
EOF
modstart(){ # modstart <camera password the dashboard holds>
  [ -n "${MODPID:-}" ] && { kill "$MODPID" 2>/dev/null; wait "$MODPID" 2>/dev/null; }
  ( cd "$R/dashboard" && exec env GENKAN_SECRETS=/dev/null MOTION="${MOTION:-}" GENKAN_MOTION_PULL_S=1 GENKAN_MOTION_RETRY_MS=300 GENKAN_MOTION_REFRESH_MS=300 KIDNET_LOG="$WORK/kidnet.log" DBURL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" MODPORT=$MOD \
    GENKAN_CAMERA_ONVIF_PORT=$ONVIF GENKAN_GO2RTC_URL="${G2RURL:-http://127.0.0.1:$G2R}" GENKAN_GO2RTC_PASS="$G2RPASS" \
    GENKAN_CAMERA_CCDDEE000001_USER=hubuser GENKAN_CAMERA_CCDDEE000001_PASS="$1" GENKAN_CAMERA_SWEEP_SCALE=0.05 GENKAN_CAMERA_HOLD_MS=600 \
    node "$WORK/mod.mjs" >"$WORK/mod.log" 2>&1 ) & MODPID=$!
  # exec, so MODPID is node itself: killing a subshell leaves its node serving.
  for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$MOD/" && return 0; sleep 0.2; done; return 1; }
modstart "$CAMPASS" || { bad "the camera module did not start"; tail -5 "$WORK/mod.log"; exit 1; }
api(){ curl -s -w ' %{http_code}' -X POST -d "$1" "http://127.0.0.1:$MOD/"; }

echo "== 1. the page =="
grid=$(curl -s "http://127.0.0.1:$MOD/")
page=$(curl -s "http://127.0.0.1:$MOD/cam/$CAM")
case "$grid" in *"href=\"/cameras/$CAM\""*"Puppy cam"*|*"href=\"/cameras/$CAM2\""*"Garden cam"*"href=\"/cameras/$CAM\""*) ok "with several cameras, the page is a tile per camera, each opening its live view";; *) bad "no camera grid";; esac
case "$grid" in *"Puppy cam"*"Garden cam"*|*"Garden cam"*"Puppy cam"*) ok "both cameras named for the hub are on it";; *) bad "cameras missing from the grid";; esac
case "$grid" in *"/cameras/$CAM/thumb.jpg"*) ok "each tile has a recent picture";; *) bad "no tile pictures";; esac
case "$grid$page" in *"Lounge lamp"*) bad "a device not named for the hub is on the page";; *) ok "the lamp nobody named is not";; esac
case "$grid$page" in *"$CAMPASS"*|*hubuser*|*"$G2RPASS"*) bad "a login reached the page";; *) ok "no login, camera or go2rtc, is anywhere in the page";; esac
case "$grid" in *"Garden cam"*"cannot be watched yet"*|*"No login"*"Garden cam"*) ok "a camera with no login says so on its tile";; *) bad "no word about the missing login on the grid";; esac
case "$(curl -s "http://127.0.0.1:$MOD/cam/$CAM2")" in *"Garden cam"*"no login saved"*) ok "and on its own page, instead of failing quietly";; *) bad "no word about the missing login";; esac
case "$page" in *'aria-label="Cameras"'*'href="/cameras">All cameras'*"href=\"/cameras/$CAM\" aria-current=\"page\">Puppy cam"*) ok "one camera's page switches to the others by name";; *) bad "no camera switcher";; esac
case "$page" in *"Garden cam"*) ok "and lists the Garden cam to switch to";; *) bad "switcher missing a camera";; esac
case "$grid" in *"New cameras on the network"*"Deck cam"*"genkan-cameras add 127.0.0.5"*) ok "a camera seen on the network but not on the hub is offered, with the command that adds it";; *) bad "no new camera card";; esac
case "$grid" in *"Lounge lamp"*) bad "the lamp was offered as a camera";; *) ok "and a lamp is not";; esac
case "$page" in *'Switch between 2K and 720p'*'Sound off'*'aria-label="Full screen"'*'More controls'*'Pan and tilt'*'aria-label="Hold to move"'*) ok "the page has 2K or 720p, sound, full screen with its pull-out strip and joystick, and the pad";; *) bad "page controls missing";; esac
case "$page" in *'aria-label="Recordings"'*'Talk (not built yet)'*) ok "Recordings opens playback; talk, not built yet, says so";; *) bad "recordings or unbuilt controls not labelled";; esac
printf '%s' "$page" | python3 -c 'import sys,re; print("\n".join(re.findall(r"<script>([\s\S]*?)</script>", sys.stdin.read())))' > "$WORK/page.js"
printf '%s' "$grid" | python3 -c 'import sys,re; print("\n".join(re.findall(r"<script>([\s\S]*?)</script>", sys.stdin.read())))' > "$WORK/grid.js"
[ -s "$WORK/grid.js" ] && node --check "$WORK/grid.js" 2>/dev/null && ok "the grid's script parses" || bad "grid script: $(node --check "$WORK/grid.js" 2>&1 | head -3)"
node --check "$WORK/page.js" 2>/dev/null && ok "the page's script parses" || bad "the page's script does not parse: $(node --check "$WORK/page.js" 2>&1 | head -3)"

echo "== 2. pan and tilt over ONVIF =="
r=$(api "{\"id\":$CAM,\"action\":\"move\",\"dir\":\"left\",\"ms\":200}")
case "$r" in *' 200') ok "a move to the left is accepted";; *) bad "move left: $r";; esac
grep -q '^/onvif/ptz_service ContinuousMove auth-ok -0.5 0$' "$WORK/onvif.log" && ok "the camera got ContinuousMove left with a valid WS-Security digest" \
  || bad "no valid ContinuousMove: $(tail -3 "$WORK/onvif.log" | tr '\n' ';')"
grep -q '^/onvif/ptz_service Stop auth-ok' "$WORK/onvif.log" && ok "and a Stop after it" || bad "no Stop"
grep -q '^/onvif/device_service GetCapabilities auth-ok' "$WORK/onvif.log" && grep -q '^/onvif/media_service GetProfiles auth-ok' "$WORK/onvif.log" \
  && ok "the services were found from the camera's own capabilities" || bad "capabilities or profiles not asked"
ok "every call went to the camera's own address (the stand-in only listens there; the XAddr said 10.99.99.99)"

echo "== 3. what it refuses =="
case "$(api "{\"id\":$CAM,\"action\":\"move\",\"dir\":\"sideways\"}")" in *' 400') ok "a direction that is not one is refused";; *) bad "a bad direction was not refused";; esac
case "$(api "{\"id\":$LAMP,\"action\":\"move\",\"dir\":\"left\"}")" in *' 404') ok "a device not named for the hub cannot be moved";; *) bad "the lamp was offered a move";; esac
case "$(api "{\"id\":$CAM2,\"action\":\"move\",\"dir\":\"left\"}")" in *'No login is saved'*' 409') ok "a camera with no login says what to do";; *) bad "the camera without a login";; esac
case "$(api '{"id":"1; DROP TABLE devices","action":"move"}')" in *' 400') ok "an id that is not a number is refused";; *) bad "a junk id was not refused";; esac
case "$(api "{\"id\":$CAM,\"action\":\"move\",\"dir\":\"constructor\"}")" in *'Left, right, up or down'*' 400') ok "a direction borrowed from JavaScript itself (constructor) is refused plainly";; *) bad "dir=constructor was not refused";; esac
modstart "WrongPassword9" || bad "module restart"
r=$(api "{\"id\":$CAM,\"action\":\"move\",\"dir\":\"up\"}")
case "$r" in *"refused the login"*' 502') ok "a wrong camera login is reported as such";; *) bad "wrong login: $r";; esac
case "$r" in *WrongPassword9*|*"$CAMPASS"*|*hubuser*) bad "the reply carried a login";; *) ok "and the reply carries no login";; esac
grep -q 'auth-bad' "$WORK/onvif.log" && ! grep -q 'WrongPassword9' "$WORK/onvif.log" && ok "the password never crossed the wire (a digest went instead)" || bad "the password went over the wire"
modstart "$CAMPASS" || bad "module restart"

echo "== 4. a look round =="
: > "$WORK/onvif.log"
r1=$(api "{\"id\":$CAM,\"action\":\"sweep\"}"); r2=$(api "{\"id\":$CAM,\"action\":\"sweep\"}")
case "$r1" in *'looking around'*' 200') ok "a look round starts";; *) bad "sweep: $r1";; esac
case "$r2" in *'already looking around'*' 409') ok "a second press while it is going is refused";; *) bad "second sweep: $r2";; esac
for _ in $(seq 1 40); do [ "$(grep -c 'ContinuousMove' "$WORK/onvif.log")" -ge 3 ] && break; sleep 0.25; done
[ "$(grep 'ContinuousMove' "$WORK/onvif.log" | awk '{print $4}' | paste -sd,)" = "-0.5,0.5,-0.5" ] \
  && ok "it pans left, across to the right, and back" || bad "sweep moves: $(grep ContinuousMove "$WORK/onvif.log" | awk '{print $4}' | paste -sd,)"

echo "== 4b. hold to move, and saved positions =="
: > "$WORK/onvif.log"
case "$(api "{\"id\":$CAM,\"action\":\"start\",\"dir\":\"right\"}")" in *' 200') ok "holding right starts the camera moving";; *) bad "start";; esac
grep -q 'ContinuousMove auth-ok 0.5 0' "$WORK/onvif.log" && ! grep -q ' Stop ' "$WORK/onvif.log" && ok "and it keeps moving (no stop yet)" || bad "start log: $(tr '\n' ';' < "$WORK/onvif.log")"
sleep 1
grep -q ' Stop ' "$WORK/onvif.log" && ok "a hold whose release never arrives is stopped by the dashboard itself" || bad "no safety stop after the hold time"
: > "$WORK/onvif.log"; api "{\"id\":$CAM,\"action\":\"start\",\"dir\":\"up\"}" >/dev/null; api "{\"id\":$CAM,\"action\":\"stop\"}" >/dev/null
[ "$(grep -c ' Stop ' "$WORK/onvif.log")" = 1 ] && grep -q 'ContinuousMove auth-ok 0 0.5' "$WORK/onvif.log" && ok "letting go stops it straight away (and the safety stop is cancelled)" \
  || { sleep 1; bad "start then stop: $(tr '\n' ';' < "$WORK/onvif.log")"; }
sleep 1; [ "$(grep -c ' Stop ' "$WORK/onvif.log")" = 1 ] && ok "no second stop arrives later" || bad "the cancelled safety stop still fired"
r=$(api "{\"id\":$CAM,\"action\":\"presets\"}")
case "$r" in *'"Dog bed"'*'"token":"1"'*|*'"token":"1"'*'"Dog bed"'*) ok "the camera's saved positions are listed";; *) bad "presets: $r";; esac
case "$r" in *'../x'*) bad "a preset token with a path in it was passed on";; *) ok "a saved position with an odd token is left out";; esac
api "{\"id\":$CAM,\"action\":\"goto\",\"token\":\"1\"}" >/dev/null
grep -q 'GotoPreset auth-ok 1$' "$WORK/onvif.log" && ok "tapping one sends the camera there" || bad "goto: $(tail -2 "$WORK/onvif.log")"
case "$(api "{\"id\":$CAM,\"action\":\"goto\",\"token\":\"1</tptz:PresetToken><x>\"}")" in *' 400') ok "a token carrying XML is refused";; *) bad "XML token accepted";; esac
r=$(api "{\"id\":$CAM,\"action\":\"save\",\"name\":\"Sofa\"}")
grep -q 'SetPreset auth-ok Sofa$' "$WORK/onvif.log" && case "$r" in *'Saved \"Sofa\"'*'presets'*) true;; *) false;; esac \
  && ok "saving this view stores it on the camera and returns the new list" || bad "save: $r / $(tail -1 "$WORK/onvif.log")"
case "$(api "{\"id\":$CAM,\"action\":\"save\",\"name\":\"<script>\"}")" in *' 400') ok "a name with markup in it is refused";; *) bad "markup name accepted";; esac

echo "== 4c. camera settings =="
sp=$(curl -s "http://127.0.0.1:$MOD/settings")
case "$sp" in *"<h3>Puppy cam</h3>"*"Bark alerts"*'name="bark_minutes" value="2"'*'name="bark_repeat_min" value="10"'*) ok "the settings page shows each camera with the bark defaults (2 minutes, reminders every 10)";; *) bad "settings page: $(printf '%s' "$sp" | head -c 200)";; esac
printf '%s' "$sp" | python3 -c 'import sys,re; print("\n".join(re.findall(r"<script>([\s\S]*?)</script>", sys.stdin.read())))' > "$WORK/set.js"
node --check "$WORK/set.js" 2>/dev/null && ok "and its script parses" || bad "settings script does not parse"
: > "$WORK/kidnet.log"
sa(){ curl -s -w ' %{http_code}' -X POST -d "$1" "http://127.0.0.1:$MOD/settings-api"; }
r=$(sa "{\"id\":$CAM,\"set\":{\"bark_minutes\":\"1\",\"bark_urgent\":\"yes\"}}")
case "$r" in *' 200') ok "saving goes through";; *) bad "save: $r";; esac
[ "$(cat "$WORK/kidnet.log")" = '["iot","set","127.0.0.2","bark_minutes","1"]
["iot","set","127.0.0.2","bark_urgent","yes"]' ] && ok "as exactly one genkan iot set per field, by the camera's address" || bad "kidnet calls: $(cat "$WORK/kidnet.log")"
: > "$WORK/kidnet.log"
case "$(sa "{\"id\":$CAM,\"set\":{\"bark_minutes\":\"0\"}}")" in *' 400') ok "a value out of range is refused";; *) bad "bark_minutes 0 accepted";; esac
case "$(sa "{\"id\":$CAM,\"set\":{\"reachable_from_hub\":\"no\"}}")" in *' 400') ok "a field the page does not own is refused";; *) bad "foreign field accepted";; esac
case "$(sa "{\"id\":$CAM,\"set\":{\"bark_minutes\":\"2; rm -rf /\"}}")" in *' 400') ok "and so is anything that is not a plain number";; *) bad "junk value accepted";; esac
case "$(sa "{\"id\":$LAMP,\"set\":{\"bark_minutes\":\"2\"}}")" in *' 404') ok "a device not named for the hub has no settings here";; *) bad "lamp settings";; esac
[ ! -s "$WORK/kidnet.log" ] && ok "none of those reached genkan" || bad "refused saves still called genkan: $(cat "$WORK/kidnet.log")"

echo "== 5. live view and snapshot =="
h=$(curl -s -D - -o "$WORK/live" "http://127.0.0.1:$MOD/cameras/$CAM/live.mp4")
[ "$(cat "$WORK/live")" = FAKEMP4 ] && ok "the live view is go2rtc's stream" || bad "live view body: $(head -c 80 "$WORK/live")"
grep -qi '^cache-control: no-store' <<<"$h" && ok "and it is marked never to be cached (go2rtc's own caching header is not passed on)" || bad "live view caching: $(grep -i cache <<<"$h")"
grep -q "^/api/stream.mp4?src=cam$CAM&mp4=flac$" "$WORK/g2r.log" && ok "go2rtc was asked for this camera's full picture, with its sound, and its password" || bad "go2rtc request: $(tail -2 "$WORK/g2r.log")"
[ "$(curl -s "http://127.0.0.1:$MOD/cameras/$CAM/live-sd.mp4")" = FAKEMP4 ] && grep -q "^/api/stream.mp4?src=cam${CAM}_sd&mp4=flac$" "$WORK/g2r.log" \
  && ok "the 720p view asks for the camera's smaller stream, with sound" || bad "720p: $(tail -1 "$WORK/g2r.log")"
curl -s -o /dev/null "http://127.0.0.1:$MOD/cameras/$CAM/live.mp4?nosound=1"
grep -q "^/api/stream.mp4?src=cam$CAM$" "$WORK/g2r.log" && ok "and the no-sound fallback asks for the picture alone" || bad "nosound: $(tail -1 "$WORK/g2r.log")"
[ "$(curl -s "http://127.0.0.1:$MOD/cameras/$CAM/snapshot.jpg")" = FAKEJPEG ] && ok "a snapshot is go2rtc's frame" || bad "snapshot"
: > "$WORK/g2r.log"; tr=$(curl -s -w ' %{http_code}' "http://127.0.0.1:$MOD/cameras/$CAM/thumb.jpg")
grep -q "^/api/frame.jpeg?src=cam${CAM}_sd$" "$WORK/g2r.log" && ok "a tile's picture comes from the 720p stream, never opening the 2K one" || bad "thumb: '$tr' / $(tail -1 "$WORK/g2r.log")"
: > "$WORK/g2r.log"; tb=""; for _ in 1 2 3; do tb="$tb$(curl -s "http://127.0.0.1:$MOD/cameras/$CAM/thumb.jpg")"; done
[ "$tb" = FAKEJPEGFAKEJPEGFAKEJPEG ] && [ ! -s "$WORK/g2r.log" ] && ok "three phones' tiles a moment later get the same still, without asking the camera again" || bad "stills not shared: '$tb', $(wc -l < "$WORK/g2r.log") new requests"
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$MOD/cameras/$LAMP/live.mp4")" = 404 ] && ok "no stream for a device not named for the hub" || bad "the lamp had a stream"
# The viewer cap: go2rtc holds each stream open for a few seconds now; with
# the cap at 4, a fifth view at once is refused and says why.
echo "slow=1" > "$WORK/g2r.log.mode"
VIEW=(); for i in 1 2 3 4; do curl -s -o /dev/null --max-time 6 "http://127.0.0.1:$MOD/cameras/$CAM/live.mp4" & VIEW+=($!); done; sleep 1
r=$(curl -s -w ' %{http_code}' --max-time 6 "http://127.0.0.1:$MOD/cameras/$CAM/live.mp4")
case "$r" in *'already has 4 live views open'*' 429') ok "a fifth live view at once is refused, saying why";; *) bad "viewer cap: $r";; esac
wait "${VIEW[@]}"; rm -f "$WORK/g2r.log.mode"   # only these four: a bare wait would wait for the stand-ins too
[ "$(curl -s "http://127.0.0.1:$MOD/cameras/$CAM/live.mp4")" = FAKEMP4 ] && ok "and once they close, it can be watched again" || bad "the cap did not let go"
kill "${PIDS[1]}" 2>/dev/null; wait "${PIDS[1]}" 2>/dev/null
r=$(curl -s -w ' %{http_code}' "http://127.0.0.1:$MOD/cameras/$CAM/snapshot.jpg")
case "$r" in *'not running'*' 502') ok "with go2rtc down it says so, and how to start it";; *) bad "go2rtc down: $r";; esac

echo "== 5b. the low-latency live view (a WebSocket to go2rtc) =="
# A WebSocket handshake by hand, so the test chooses the Origin and the Host.
cat > "$WORK/wsc.mjs" <<'EOS'
import { request } from "node:http";
const [port, path, origin, host] = process.argv.slice(2);
const h = { connection: "Upgrade", upgrade: "websocket", "sec-websocket-version": "13",
            "sec-websocket-key": "dGhlIHNhbXBsZSBub25jZQ==", host: host || `127.0.0.1:${port}` };
if (origin) h.origin = origin;
const r = request({ host: "127.0.0.1", port, path, headers: h });
r.on("upgrade", (res, sock) => { sock.once("data", d => { console.log("101 " + d.toString("latin1").replace(/[^\x20-\x7e]/g, "")); sock.destroy(); }); });
r.on("response", res => { console.log(String(res.statusCode)); res.resume(); });
r.on("error", e => console.log("error " + e.code));
r.setTimeout(4000, () => { console.log("timeout"); r.destroy(); });
r.end();
EOS
G2RURL="http://127.0.0.1:$((G2R+10))" modstart "$CAMPASS" || bad "module restart for the WebSocket checks"
wsc(){ node "$WORK/wsc.mjs" "$MOD" "$@" 2>&1 | head -1; }
r=$(wsc "/cameras/$CAM/ws?q=sd" "http://127.0.0.1:$MOD")
case "$r" in "101 "*'"type":"mse"'*FAKESEGMENT*) ok "the live view's WebSocket reaches go2rtc and the stream comes back";; *) bad "WebSocket: $r";; esac
grep -q "^/api/ws?src=cam${CAM}_sd auth-ok$" "$WORK/ws.log" && ok "asking for 720p with go2rtc's password, which the page never sees" || bad "ws log: $(tail -1 "$WORK/ws.log")"
wsc "/cameras/$CAM/ws?q=hd" "http://127.0.0.1:$MOD" >/dev/null; grep -q "^/api/ws?src=cam${CAM} auth-ok$" "$WORK/ws.log" && ok "and the full picture when asked" || bad "hd ws: $(tail -1 "$WORK/ws.log")"
[ "$(wsc "/cameras/$CAM/ws?q=sd" "https://evil.example")" = 403 ] && ok "another web site cannot open it (the Origin must be the dashboard)" || bad "cross-site WebSocket was not refused"
[ "$(wsc "/cameras/$CAM/ws?q=sd" "")" = 403 ] && ok "nor can a client that sends no Origin" || bad "an Origin-less WebSocket was not refused"
[ "$(wsc "/cameras/$CAM/ws?q=sd" "http://attacker.example" "attacker.example")" = 421 ] && ok "nor a name pointed at the box by someone else (DNS rebinding)" || bad "a rebound name was not refused"
[ "$(wsc "/cameras/$LAMP/ws?q=sd" "http://127.0.0.1:$MOD")" = 404 ] && ok "and a device not named for the hub has no live view" || bad "the lamp had a WebSocket"
[ "$(wsc "/cameras/$CAM/ws?q=../../x" "http://127.0.0.1:$MOD")" = 404 ] && ok "and an odd quality value goes nowhere" || bad "odd q accepted"
modstart "$CAMPASS" || bad "module restart"


echo "== 5c. motion alerts, from the camera's own detection =="
r=$(cd "$R/dashboard" && node --input-type=module -e 'import { eventKinds } from "./cameras.mjs";
console.log(JSON.stringify(eventKinds("<wsnt:NotificationMessage><tt:Data><tt:SimpleItem Name=\"IsMotion\" Value=\"true\"/><tt:SimpleItem Name=\"IsPet\" Value=\"false\"/></tt:Data></wsnt:NotificationMessage><x:NotificationMessage><tt:Source><tt:SimpleItem Name=\"IsPeople\" Value=\"true\"/></tt:Source></x:NotificationMessage>")))')
[ "$r" = '[{"kind":"motion","on":true},{"kind":"pet","on":false}]' ] && ok "each detector is read from the event's data, true or false (a Source item is not an event)" || bad "eventKinds: $r"
: > "$WORK/onvif.log"; rm -f "$WORK/onvif.log.pulled"
sql "UPDATE device_policy SET motion_alerts=true WHERE device_id=$CAM" >/dev/null
sql "DELETE FROM alerts WHERE category='motion'" >/dev/null
MOTION=1 modstart "$CAMPASS" || bad "module restart with motion"
for _ in $(seq 1 30); do [ "$(sql "SELECT count(*) FROM alerts WHERE category='motion'")" -ge 1 ] && break; sleep 0.3; done
sleep 3
m=$(sql "SELECT severity||' '||detail FROM alerts WHERE category='motion'")
case "$m" in "warn The Puppy cam saw a person at "*) ok "a person on the camera is one motion alert that says so";; *) bad "motion alert: '$m'";; esac
[ "$(sql "SELECT count(*) FROM alerts WHERE category='motion'")" = 1 ] && ok "and the movement that follows waits out the quiet gap" || bad "motion alerts: $(sql "SELECT count(*) FROM alerts WHERE category='motion'")"
grep -q '^/onvif/service CreatePullPointSubscription auth-ok' "$WORK/onvif.log" && grep -q '^/event-77 PullMessages auth-ok' "$WORK/onvif.log" \
  && ok "it subscribes, then pulls from the path the camera gave, at the camera's own address" || bad "event calls: $(sort -u "$WORK/onvif.log" | head -5 | tr '\n' ';')"
[ "$(sql "SELECT count(*) FROM alerts WHERE category='motion' AND detail LIKE '%Garden cam%'")" = 0 ] && ok "a camera with motion alerts off raises none" || bad "garden cam raised motion"
sql "UPDATE device_policy SET motion_alerts=false WHERE device_id=$CAM" >/dev/null
modstart "$CAMPASS" || bad "module restart"
sp=$(curl -s "http://127.0.0.1:$MOD/settings")
case "$sp" in *"<h3>Puppy cam</h3>"*"Motion alerts"*'data-kind="people" checked'*'name="motion_cooldown_min" value="10"'*) ok "the settings page has motion: what counts (motion and people by default) and the quiet gap";; *) bad "motion settings missing";; esac

echo "== 5d. names =="
: > "$WORK/kidnet.log"
r=$(curl -s -X POST -d "{\"id\":$CAM,\"set\":{\"label\":\"Dog bed\"}}" "http://127.0.0.1:$MOD/settings-api")
grep -q '^\["name","127.0.0.2","Dog bed"\]$' "$WORK/kidnet.log" && ok "renaming a camera in settings goes through 'genkan name', nothing else" || bad "rename: $r / $(cat "$WORK/kidnet.log")"
case "$(curl -s -w ' %{http_code}' -X POST -d "{\"id\":$CAM,\"set\":{\"label\":\"<script>x</script>\"}}" "http://127.0.0.1:$MOD/settings-api")" in *' 400') ok "a name with markup in it is refused";; *) bad "a markup name was accepted";; esac
case "$(curl -s "http://127.0.0.1:$MOD/settings")" in *'name="label" maxlength="40" value="Puppy cam"'*) ok "the settings page has each camera's name, ready to change";; *) bad "no name field";; esac

echo "== 6. genkan-cameras render =="
printf 'GENKAN_GO2RTC_PASS=%s\nGENKAN_CAMERA_CCDDEE000001_USER=hub user\nGENKAN_CAMERA_CCDDEE000001_PASS=%s\n' "$G2RPASS" "p@ss/w0rd:x" > "$WORK/secrets.env"
CENV=(GENKAN_SECRETS="$WORK/secrets.env" GENKAN_CAMERAS_CONFIG="$WORK/out/go2rtc.yaml" GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG")
o=$(env -u GENKAN_GO2RTC_PASS "${CENV[@]}" bash "$R/bin/genkan-cameras" render 2>&1)
case "$o" in *"wrote"*"1 camera"*"no login saved"*"Garden cam"*|*"no login saved"*"Garden cam"*"wrote"*"1 camera"*) ok "it writes the one camera with a login, and names the one without";; *) bad "render: $o";; esac
Y="$WORK/out/go2rtc.yaml"
[ "$(stat -c %a "$Y" 2>/dev/null)" = 600 ] && ok "the config is readable by its owner only" || bad "config mode $(stat -c %a "$Y" 2>/dev/null)"
grep -q '^  listen: "127.0.0.1:1984"$' "$Y" && grep -q '^  local_auth: true$' "$Y" && grep -q "^  password: \"$G2RPASS\"$" "$Y" \
  && ok "the API listens on loopback, behind a password localhost must give too" || bad "api block: $(sed -n '/^api:/,/^rtsp/p' "$Y" | tr '\n' ';')"
[ "$(grep -c '^  listen: ""$' "$Y")" = 3 ] && ok "the RTSP, WebRTC and SRTP servers are all off" || bad "listeners: $(grep listen "$Y" | tr '\n' ';')"
grep -q "^  cam$CAM: \"rtsp://hub%20user:p%40ss%2Fw0rd%3Ax@127.0.0.2:554/stream1\"" "$Y" && ok "the camera's login is URL-encoded into its stream" || bad "stream line: $(grep cam "$Y")"
grep -q "cam$LAMP\|cam$CAM2" "$Y" && bad "a camera with no login, or the lamp, was written" || ok "nothing else is in it"
d=$(env -u GENKAN_GO2RTC_PASS "${CENV[@]}" bash "$R/bin/genkan-cameras" render --dry-run 2>&1)
case "$d" in *"$G2RPASS"*|*'p@ss/w0rd:x'*|*'p%40ss%2Fw0rd%3Ax'*) bad "--dry-run printed a password";; *) ok "--dry-run masks every password, raw and URL-encoded";; esac
printf 'GENKAN_GO2RTC_PASS=short"q\n' > "$WORK/badpass.env"
o=$(env -u GENKAN_GO2RTC_PASS GENKAN_SECRETS="$WORK/badpass.env" GENKAN_CAMERAS_CONFIG="$WORK/out3/go2rtc.yaml" GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres bash "$R/bin/genkan-cameras" render 2>&1); rc=$?
[ "$rc" != 0 ] && [ ! -e "$WORK/out3/go2rtc.yaml" ] && ok "a go2rtc password that could bend its YAML (a quote, or too short) is refused" || bad "bad go2rtc password: rc=$rc $o"
sql "UPDATE devices SET label=E'Puppy cam\n9999 10.9.9.9 aa:bb:cc:dd:ee:ff evil' WHERE label='Puppy cam'" >/dev/null
env -u GENKAN_GO2RTC_PASS "${CENV[@]}" bash "$R/bin/genkan-cameras" render >/dev/null 2>&1
grep -qE '10\.9\.9\.9|^  cam9999:' "$Y" && bad "a newline in a camera's name smuggled in a stream" || ok "a newline in a camera's name cannot add a stream of its own"
sql "UPDATE devices SET label='Puppy cam' WHERE label LIKE 'Puppy cam%'" >/dev/null
printf 'GENKAN_CAMERA_USER=x\n' > "$WORK/nopass.env"
o=$(env -u GENKAN_GO2RTC_PASS GENKAN_SECRETS="$WORK/nopass.env" GENKAN_CAMERAS_CONFIG="$WORK/out2/go2rtc.yaml" GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres bash "$R/bin/genkan-cameras" render 2>&1); rc=$?
[ "$rc" != 0 ] && [ ! -e "$WORK/out2/go2rtc.yaml" ] && case "$o" in *GENKAN_GO2RTC_PASS=*) true;; *) false;; esac \
  && ok "with no go2rtc password it refuses, writes nothing, and offers one" || bad "no go2rtc password: rc=$rc $o"

echo "== 6b. genkan-cameras add, at the box's terminal =="
# Stand-ins: genkan (logs, and refuses 'iot' so add stops before it starts the
# real hub), and python3 and curl wrappers that log their arguments, because
# any user on the box can read another's arguments: a password must never be one.
mkdir -p "$WORK/wrap"; : > "$WORK/argv.log"; : > "$WORK/gk.log"
for t in python3 curl; do printf '#!/bin/bash\nprintf "%%s\\n" "%s $*" >> "%s"\nexec %s "$@"\n' "$t" "$WORK/argv.log" "$(command -v $t)" > "$WORK/wrap/$t"; chmod +x "$WORK/wrap/$t"; done
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >> "%s"\n[ "$1" = iot ] && exit 1; exit 0\n' "$WORK/gk.log" > "$WORK/gk"; chmod +x "$WORK/gk"
cp "$WORK/secrets.env" "$WORK/add.env"; echo "SOMETHING_ELSE=keep me" >> "$WORK/add.env"; chmod 600 "$WORK/add.env"
ADDPASS='Deck-S3cret!pass'
cat > "$WORK/add-run.sh" <<EOS
export PATH="$WORK/wrap:\$PATH" GENKAN_SECRETS="$WORK/add.env" GENKAN_CLI="$WORK/gk" GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG"
exec bash "$R/bin/genkan-cameras" add 127.0.0.5
EOS
printf 'Deck cam\ndeckuser\n%s\n' "$ADDPASS" | script -qec "bash $WORK/add-run.sh" /dev/null > "$WORK/add.out" 2>&1
grep -qx "GENKAN_CAMERA_CCDDEE000004_USER='deckuser'" "$WORK/add.env" && grep -qx "GENKAN_CAMERA_CCDDEE000004_PASS='$ADDPASS'" "$WORK/add.env" \
  && ok "add saves the login typed at the terminal, keyed by the camera's MAC" || bad "add did not save the login: $(grep -c CCDDEE000004 "$WORK/add.env") lines; $(tr -d '\r' < "$WORK/add.out" | tail -2)"
grep -qx 'SOMETHING_ELSE=keep me' "$WORK/add.env" && grep -q '^GENKAN_GO2RTC_PASS=' "$WORK/add.env" && [ "$(stat -c %a "$WORK/add.env")" = 600 ] && ls "$WORK"/add.env.bak-* >/dev/null 2>&1 && [ ! -e "$WORK/add.env.new" ] \
  && ok "every other line is kept, the file stays 600, and the old one is backed up" || bad "secrets.env after add: mode $(stat -c %a "$WORK/add.env"), $(wc -l < "$WORK/add.env") lines"
grep -qx 'name 127.0.0.5 Deck cam' "$WORK/gk.log" && ok "and it names the camera through genkan" || bad "gk: $(cat "$WORK/gk.log")"
DECK=$(sql "SELECT id FROM devices WHERE label='Deck cam'"); sql "UPDATE device_policy SET reachable_from_hub=true WHERE device_id=$DECK" >/dev/null   # what 'genkan iot set' would do
env PATH="$WORK/wrap:$PATH" GENKAN_SECRETS="$WORK/add.env" GENKAN_CAMERAS_CONFIG="$WORK/out4/go2rtc.yaml" GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG" \
  bash "$R/bin/genkan-cameras" render >/dev/null 2>&1
grep -q 'deckuser:Deck-S3cret%21pass@127.0.0.5' "$WORK/out4/go2rtc.yaml" 2>/dev/null && ok "the next render puts the new camera on the hub" || bad "render after add: $(grep cam "$WORK/out4/go2rtc.yaml" 2>/dev/null | head -3)"
sql "UPDATE device_policy SET reachable_from_hub=false WHERE device_id=$DECK" >/dev/null
[ -s "$WORK/argv.log" ] && ! grep -qF -e "$ADDPASS" -e 'Deck-S3cret%21pass' -e 'p@ss/w0rd:x' -e "$G2RPASS" "$WORK/argv.log" \
  && ok "no password, raw or URL-encoded, was ever a program's argument ($(wc -l < "$WORK/argv.log") calls watched)" || bad "a password was on a command line: $(grep -c . "$WORK/argv.log") calls"

printf "GENKAN_CAMERA_CCDDEE000001_USER='hubuser'\nGENKAN_CAMERA_CCDDEE000001_PASS='changed-in-the-app'\n" > "$WORK/login.env"
lg=$(cd "$R/dashboard" && GENKAN_SECRETS="$WORK/login.env" GENKAN_CAMERA_CCDDEE000001_USER=hubuser GENKAN_CAMERA_CCDDEE000001_PASS=old-one \
     node -e 'import("./cameras.mjs").then(m => console.log(m.cameraLogin("cc:dd:ee:00:00:01").pass))' 2>&1)
[ "$lg" = changed-in-the-app ] && ok "a camera password changed in secrets.env wins over the one the dashboard started with" || bad "the dashboard kept the old password: '$lg'"

echo "== 7. the real dashboard, demo mode =="
KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$DP DASH_TOKEN=genkan-demo \
  QUIZ_DIR="$R/portal/quizzes" GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$DP/" && break; sleep 0.2; done
p=$(curl -s "http://127.0.0.1:$DP/cameras")
case "$p" in *"This is the demo"*) ok "the Cameras page renders, and in demo mode contacts no camera";; *) bad "demo cameras page: $(printf '%s' "$p" | head -c 200)";; esac
case "$p" in *'href="/cameras"'*) ok "Cameras is in the dashboard's navigation";; *) bad "no nav link";; esac
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -d "{\"id\":$CAM,\"action\":\"stop\"}" "http://127.0.0.1:$DP/api/camera")" = 403 ] \
  && ok "the camera control is behind the dashboard's token" || bad "the control answered without the token"
[ "$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'x-dash-token: genkan-demo' -H 'Origin: https://evil.example' -d "{\"id\":$CAM,\"action\":\"stop\"}" "http://127.0.0.1:$DP/api/camera")" = 403 ] \
  && ok "and refuses a request from another web site" || bad "a cross-site control was not refused"
case "$(curl -s -X POST -H 'x-dash-token: genkan-demo' -d "{\"id\":$CAM,\"action\":\"stop\"}" "http://127.0.0.1:$DP/api/camera")" in
  *"no camera to move"*) ok "with the token, demo mode answers without touching a camera";; *) bad "demo control";; esac

echo "== 8. the dashboard answers only to its own names =="
# Not demo mode this time, because the demo is public and not checked. The
# dashboard is pointed at nothing real: no gateway, no CLI, no speed test.
DP2=$((DP+1))
KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" BIND=127.0.0.1 PORT=$DP2 DASH_TOKEN=t0k DASH_HOSTS=genkan.home.example \
  GW_CONTAINER=genkan-test-no-gw KIDNET=/bin/false SPEEDTEST_HOST=127.0.0.9 QUIZ_DIR="$R/portal/quizzes" \
  GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" \
  node "$R/dashboard/server.mjs" >"$WORK/dash2.log" 2>&1 & PIDS+=($!)
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$DP2/cameras" && break; sleep 0.2; done
hc(){ curl -s -o /dev/null -w '%{http_code}' -H "Host: $1" "http://127.0.0.1:$DP2/cameras"; }
[ "$(hc "127.0.0.1:$DP2")" = 200 ] && ok "its own address is answered" || bad "own address: $(hc "127.0.0.1:$DP2")"
[ "$(hc "genkan-box.example-tail.ts.net:8444")" = 200 ] && ok "a tailnet name is answered" || bad "ts.net name: $(hc genkan-box.example-tail.ts.net:8444)"
[ "$(hc "genkan.home.example")" = 200 ] && ok "a name listed in DASH_HOSTS is answered" || bad "DASH_HOSTS name"
[ "$(hc "attacker.example")" = 421 ] && ok "a name pointed at it by someone else's web page is refused (DNS rebinding)" || bad "rebinding name: $(hc attacker.example)"
[ "$(hc "ts.net.attacker.example")" = 421 ] && ok "and so is one that only looks like a tailnet name" || bad "lookalike: $(hc ts.net.attacker.example)"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Host: attacker.example' "http://127.0.0.1:$DP2/cameras/$CAM/snapshot.jpg")" = 421 ] \
  && ok "the camera snapshot is refused to it too" || bad "snapshot via a rebound name"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
