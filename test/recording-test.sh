#!/usr/bin/env bash
# genkan:summary=Recording on motion: the seconds before, a minute after, nothing else kept, and each piece sent encrypted as it is made.
#
# dashboard/recorder.mjs (docs/CAMERAS.md, "Recording"). No camera, no cloud
# and no database: the stream is ffmpeg's test pattern with a tone, served the
# way go2rtc serves a camera, and the "cloud" is a stand-in S3 store on
# loopback that checks each request's signature with botocore (an
# implementation that is not ours) and keeps what it is given.
#
#   1. motion makes one clip: from before it started to after it stopped,
#      picture and sound; with no motion nothing is kept, and the buffer stays
#      a few seconds long
#   2. with the cloud on, every piece goes up signed, encrypted (nothing in the
#      store is readable video), and opens with the parent's key; the box's
#      own copy of the pieces is tidied once they are all up
#   3. when the store is down, pieces wait on the box and go when it is back
#   4. a clip past its camera's days is deleted, a newer one is not
#   5. a clip is served with seeking; a bad or wandering name is refused
#   6. the page lists the clip with a Play button, and settings has recording
#   7. switching recording off stops pulling the stream
#   6c. a hub that hangs up mid-stream, or goes quiet, is asked again
#   6d. pieces cut off by a restart are joined; a read error or an aborted
#      play neither crashes the dashboard nor leaves a file open
#   8. deploy.sh makes the recordings folder only on a drive of its own, never
#      in an unplugged drive's empty mount point on the system disk
#
#   Needs node, ffmpeg, ffprobe, age, age-keygen, python3 with botocore.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
for _t in node ffmpeg ffprobe age age-keygen python3 curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
python3 -c 'import botocore' 2>/dev/null || { echo "MISSING REQUIRED TOOL: python3 botocore"; exit 1; }
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d); PIDS=()
cleanup(){ for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done; rm -rf "$WORK"; }
trap cleanup EXIT
BASE=$(( 30000 + $$ % 2000 )); G2R=$BASE; STORE=$((BASE+1)); WEB=$((BASE+2))

# The stand-in go2rtc: a live test pattern with a tone, as fragmented MP4.
cat > "$WORK/g2r.mjs" <<'EOF'
import { createServer } from "node:http"; import { spawn } from "node:child_process"; import { appendFileSync, existsSync, unlinkSync } from "node:fs";
const [port, log] = process.argv.slice(2);
createServer((req, res) => {
  appendFileSync(log, req.url + "\n");
  res.writeHead(200, { "content-type": "video/mp4" });
  const f = spawn("ffmpeg", ["-hide_banner","-loglevel","error","-re","-f","lavfi","-i","testsrc=size=320x180:rate=10","-f","lavfi","-i","sine=frequency=440",
    "-c:v","libx264","-preset","ultrafast","-g","10","-c:a","flac","-f","mp4","-movflags","frag_keyframe+empty_moov+default_base_moof","pipe:1"], { stdio: ["ignore","pipe","ignore"] });
  f.stdout.pipe(res); res.on("close", () => { f.kill(); clearInterval(w); });
  // Touch <log>.drop: hang up mid-stream with no clean end (a hub restart).
  // Touch <log>.stall: stop sending but keep the connection open.
  const w = setInterval(() => {
    if (existsSync(log + ".drop")) { unlinkSync(log + ".drop"); f.stdout.unpipe(res); f.kill(); res.destroy(); }
    else if (existsSync(log + ".stall")) { unlinkSync(log + ".stall"); f.stdout.unpipe(res); f.kill(); }
  }, 100);
}).listen(Number(port), "127.0.0.1");
EOF
# The stand-in store: botocore re-signs each PUT with the shared secret and
# the request's own date; anything that does not match is refused (403).
# Touch <dir>.down to make it answer 503.
cat > "$WORK/store.py" <<'EOF'
import sys, os, time, datetime, http.server
from unittest import mock
import botocore.auth as A
from botocore.awsrequest import AWSRequest
from botocore.credentials import Credentials
port, root, log = int(sys.argv[1]), sys.argv[2], sys.argv[3]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_PUT(self):
        body = self.rfile.read(int(self.headers.get("content-length", 0)))
        if os.path.exists(root + ".down"):
            time.sleep(1.5)   # a store that is down is often slow to say so
            self.send_response(503); self.end_headers(); return
        amz = self.headers.get("x-amz-date", "")
        req = AWSRequest(method="PUT", url=f"http://127.0.0.1:{port}{self.path}", data=body)
        req.context["payload_signing_enabled"] = True
        when = datetime.datetime.strptime(amz, "%Y%m%dT%H%M%SZ")
        with mock.patch.object(A, "get_current_datetime", return_value=when):
            A.S3SigV4Auth(Credentials("testkey", "test/secret+1"), "s3", "auto").add_auth(req)
        good = req.headers["Authorization"] == self.headers.get("authorization")
        open(log, "a").write(("sig-ok " if good else "sig-BAD ") + self.path + "\n")
        if not good:
            self.send_response(403); self.end_headers(); return
        p = os.path.join(root, self.path.lstrip("/"))
        os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "wb").write(body)
        self.send_response(200); self.end_headers()
    def do_DELETE(self):
        if os.path.exists(root + ".down"):
            open(log, "a").write("del-down " + self.path + "\n")
            self.send_response(503); self.end_headers(); return
        amz = self.headers.get("x-amz-date", "")
        req = AWSRequest(method="DELETE", url=f"http://127.0.0.1:{port}{self.path}", data=b"")
        req.context["payload_signing_enabled"] = True
        with mock.patch.object(A, "get_current_datetime", return_value=datetime.datetime.strptime(amz, "%Y%m%dT%H%M%SZ")):
            A.S3SigV4Auth(Credentials("testkey", "test/secret+1"), "s3", "auto").add_auth(req)
        good = req.headers["Authorization"] == self.headers.get("authorization")
        open(log, "a").write(("del-ok " if good else "del-BAD ") + self.path + "\n")
        if not good:
            self.send_response(403); self.end_headers(); return
        p = os.path.join(root, self.path.lstrip("/"))
        if os.path.exists(p): os.remove(p)
        self.send_response(204); self.end_headers()
http.server.ThreadingHTTPServer(("127.0.0.1", port), H).serve_forever()
EOF
node "$WORK/g2r.mjs" "$G2R" "$WORK/g2r.log" & PIDS+=($!)
mkdir -p "$WORK/store"; python3 "$WORK/store.py" "$STORE" "$WORK/store" "$WORK/store.log" & PIDS+=($!)
age-keygen -o "$WORK/key.txt" 2>/dev/null; RECIP=$(grep -o 'age1[0-9a-z]*' "$WORK/key.txt")
sleep 1

alive(){ kill -0 "$RUNPID" 2>/dev/null && curl -s -o /dev/null "$W/list"; }
unsent(){ local n=0 x; for x in "$WORK"/rec/5/*.parts/seg-*.mp4; do [ -e "$x" ] && [ ! -e "$x.up" ] && n=$((n+1)); done; echo $n; }
# The recorder, driven the way the motion watch drives it. Settings come from
# $WORK/conf.json, which the test rewrites; commands from $WORK/cmd.
cat > "$WORK/run.mjs" <<EOF
import { startRecorder, recordMotion, listRecordings, recorderStatus, serveRecording, deleteClip } from "$R/dashboard/recorder.mjs";
import { camerasPage, cameraSettingsPage } from "$R/dashboard/cameras.mjs";
import { recordingsPage } from "$R/dashboard/playback.mjs";
import { readFileSync, existsSync, unlinkSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
const conf = () => JSON.parse(readFileSync("$WORK/conf.json", "utf8"));
const q = async (sql) => /record_motion/.test(sql) && !/bark_alerts/.test(sql) ? [conf()] .filter(Boolean)
  : /bark_alerts/.test(sql) ? [{ id: 5, name: "Hall cam", bark_alerts: false, bark_sensitivity: 0.3, bark_minutes: 2, bark_per_minute: 3,
      bark_repeat_min: 10, bark_bout_gap_min: 10, bark_urgent: false, motion_alerts: false, motion_kinds: "motion,people",
      motion_cooldown_min: 10, motion_urgent: false, record_motion: true, record_keep_days: 14, record_cloud: true, record_cloud_days: 30 }]
  : [{ id: 5, name: "Hall cam", ip: "127.0.0.9", mac: "02:00:00:00:00:05" }];
startRecorder(q);
createServer(async (req, res) => {
  const u = new URL(req.url, "http://x");
  if (u.pathname === "/motion") { recordMotion(5, u.searchParams.get("on") === "1", u.searchParams.get("what") || ""); return res.end("ok"); }
  if (u.pathname === "/list") return res.end(JSON.stringify({ list: listRecordings(5), status: recorderStatus(5) }));
  if (u.pathname === "/page") return res.end(await camerasPage(q));
  if (u.pathname === "/settings") return res.end(await cameraSettingsPage(q));
  if (u.pathname === "/playback") return res.end(await recordingsPage(q, 5, u));
  if (u.pathname === "/delete") return res.end(JSON.stringify(await deleteClip(5, u.searchParams.get("clip"))));
  const m = /^\/cameras\/(\d+)\/rec\/([^/]+)\.mp4$/.exec(u.pathname);
  if (m) return serveRecording(req, res, m[1], decodeURIComponent(m[2]));
  res.writeHead(404); res.end();
}).listen($WEB, "127.0.0.1");
EOF
echo '{"id":5,"name":"Hall cam","record_motion":true,"record_keep_days":14,"record_cloud":false,"record_cloud_days":30}' > "$WORK/conf.json"
mkdir -m 700 "$WORK/rec"   # the recorder never creates this itself (it may be a drive that is not plugged in)
( cd "$R/dashboard" && exec env GENKAN_SECRETS=/dev/null GENKAN_CAMERA_USER=u GENKAN_CAMERA_PASS=p GENKAN_GO2RTC_URL="http://127.0.0.1:$G2R" GENKAN_GO2RTC_PASS=x \
    GENKAN_RECORDINGS_DIR="$WORK/rec" GENKAN_RECORD_SPOOL="$WORK/spool" \
    GENKAN_RECORD_SEG_S=1 GENKAN_RECORD_STALL_S=6 GENKAN_RECORD_PRE_S=3 GENKAN_RECORD_POST_S=3 GENKAN_RECORD_TICK_MS=200 GENKAN_RECORD_REFRESH_MS=1000 GENKAN_RECORD_RETRY_MS=500 \
    GENKAN_RECORD_S3_ENDPOINT="http://127.0.0.1:$STORE" GENKAN_RECORD_S3_BUCKET=cams GENKAN_RECORD_S3_KEY_ID=testkey \
    GENKAN_RECORD_S3_SECRET='test/secret+1' GENKAN_RECORD_AGE_RECIPIENT="$RECIP" \
    node "$WORK/run.mjs" >"$WORK/run.log" 2>&1 ) & PIDS+=($!); RUNPID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$WEB/list" && break; sleep 0.2; done
W="http://127.0.0.1:$WEB"
J(){ curl -s "$W/list" | python3 -c "import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1]))" "$1"; }
clips(){ ls "$WORK/rec/5/" 2>/dev/null | grep -c '\.mp4$'; }

echo "== 1. motion makes one clip, and nothing else is kept =="
sleep 7
[ "$(clips)" = 0 ] && ok "seven seconds of no motion: nothing kept" || bad "kept without motion: $(ls "$WORK/rec/5/")"
n=$(ls "$WORK/spool/5" 2>/dev/null | wc -l)
[ "$n" -ge 1 ] && [ "$n" -le 7 ] && ok "the buffer holds only the last few seconds ($n pieces)" || bad "buffer pieces: $n"
grep -q '^/api/stream.mp4?src=cam5_sd&mp4=flac$' "$WORK/g2r.log" && ok "it records the camera's 720p stream, the one the bark listener already holds" || bad "stream asked: $(head -1 "$WORK/g2r.log")"
curl -s "$W/motion?on=1&what=a%20person" >/dev/null; sleep 4; curl -s "$W/motion?on=0" >/dev/null
for _ in $(seq 1 40); do [ "$(clips)" = 1 ] && break; sleep 0.5; done
[ "$(clips)" = 1 ] && ok "four seconds of motion makes one clip" || bad "clips: $(ls "$WORK/rec/5/" 2>/dev/null | tr '\n' ' ')"
f=$(ls "$WORK/rec/5/"*.mp4 2>/dev/null | head -1)
d=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null | cut -d. -f1)
[ -n "$d" ] && [ "$d" -ge 9 ] && [ "$d" -le 14 ] && ok "it runs from before the motion to after it ($d s for 4 s of motion, 3 s either side)" || bad "duration: '$d'"
[ "$(ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$f" 2>/dev/null | paste -sd,)" = "h264,aac" ] && ok "with picture and sound" || bad "streams: $(ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$f" 2>/dev/null)"
[ "$(J 'd["list"][0]["what"]')" = "a person" ] && ok "and says what the camera saw" || bad "what: $(J 'd["list"][0]')"
[ "$(stat -c %a "$WORK/rec/5")" = 700 ] && ok "the clips folder is the dashboard's alone (700)" || bad "mode $(stat -c %a "$WORK/rec/5")"
for _ in $(seq 1 10); do [ -s "${f%.mp4}.jpg" ] && break; sleep 0.3; done
[ "$(head -c 2 "${f%.mp4}.jpg" | od -An -tx1 | tr -d ' ')" = ffd8 ] && ok "each clip gets a still for the list" || bad "no still for the clip"

echo "== 2. the cloud copy =="
echo '{"id":5,"name":"Hall cam","record_motion":true,"record_keep_days":14,"record_cloud":true,"record_cloud_days":30}' > "$WORK/conf.json"; sleep 1.5
curl -s "$W/motion?on=1" >/dev/null; sleep 3; curl -s "$W/motion?on=0" >/dev/null
for _ in $(seq 1 40); do [ "$(clips)" = 2 ] && [ "$(J 'd["list"][0]["sent"] >= d["list"][0]["pieces"] > 0')" = True ] && break; sleep 0.5; done
up=$(find "$WORK/store" -name '*.age' | wc -l); pieces=$(J 'd["list"][0]["pieces"]')
[ "$up" -ge 5 ] && [ "$up" = "$pieces" ] && ok "every piece of the clip went to the store ($up of $pieces)" || bad "store has $up, clip has $pieces"
! grep -q 'sig-BAD' "$WORK/store.log" && grep -q 'sig-ok' "$WORK/store.log" && ok "every upload carried a valid signature (checked by botocore)" || bad "signatures: $(sort "$WORK/store.log" | uniq -c | head -3)"
o=$(find "$WORK/store" -name '*.age' | sort | head -1)
case "${o#"$WORK/store/"}" in cams/genkan/5/20[0-9][0-9]-[01][0-9]-[0-3][0-9]/[0-9]*-[0-9]*/seg-*.mp4.age) ok "filed by camera, day and clip";; *) bad "key: ${o#"$WORK/store/"}";; esac
! grep -l -a -q 'ftyp' $(find "$WORK/store" -name '*.age') && ok "nothing in the store is readable video" || bad "plaintext video in the store"
age -d -i "$WORK/key.txt" "$o" > "$WORK/dec.mp4" 2>/dev/null && [ "$(ffprobe -v error -show_entries stream=codec_name -of csv=p=0 "$WORK/dec.mp4" | paste -sd,)" = "h264,aac" ] \
  && ok "the parent's key opens a piece back into video" || bad "decrypt failed"
id2=$(J 'd["list"][0]["id"]')
for _ in $(seq 1 20); do [ ! -d "$WORK/rec/5/$id2.parts" ] && break; sleep 0.5; done
[ ! -d "$WORK/rec/5/$id2.parts" ] && [ -f "$WORK/rec/5/$id2.mp4" ] && ok "once all are up, only the joined clip stays on the box" || bad "parts left: $(ls "$WORK/rec/5")"

echo "== 3. when the store is down =="
touch "$WORK/store.down"; before=$(find "$WORK/store" -name '*.age' | wc -l)
curl -s "$W/motion?on=1" >/dev/null; sleep 2; curl -s "$W/motion?on=0" >/dev/null; sleep 6
[ "$(find "$WORK/store" -name '*.age' | wc -l)" = "$before" ] && [ "$(J 'd["status"]["cloud"]["waiting"] > 0')" = True ] && [ -n "$(J 'd["status"]["cloud"]["lastErr"]')" ] \
  && ok "pieces wait on the box, and the page is told why" || bad "down: $(J 'd["status"]["cloud"]')"
id3=$(J 'd["list"][0]["id"]')
for _ in $(seq 1 20); do [ -e "$WORK/rec/5/$id3.mp4" ] && break; sleep 0.5; done; sleep 3   # joined, then a few prunes re-offer its pieces
w=$(J 'd["status"]["cloud"]["waiting"]'); u=$(unsent)
[ "$w" = "$u" ] && [ "$u" -gt 0 ] && ok "each waiting piece is counted, and retried, once, however many minutes the store is down ($w)" || bad "waiting $w for $u unsent pieces"
rm -f "$WORK/store.down"
for _ in $(seq 1 30); do [ "$(J 'd["status"]["cloud"]["waiting"]')" = 0 ] && break; sleep 0.5; done
[ "$(J 'd["status"]["cloud"]["waiting"]')" = 0 ] && [ "$(find "$WORK/store" -name '*.age' | wc -l)" -gt "$before" ] && ok "and go up once it is back" || bad "after: $(J 'd["status"]["cloud"]')"

echo "== 4. kept for the camera's days =="
old=$(date -d '20 days ago' +%Y%m%d-%H%M%S); new=$(date -d '2 days ago' +%Y%m%d-%H%M%S)
for c in $old $new; do cp "$f" "$WORK/rec/5/$c.mp4"; echo '{"start":0,"what":"movement","pieces":1}' > "$WORK/rec/5/$c.json"; done
sleep 2.5
[ ! -e "$WORK/rec/5/$old.mp4" ] && [ ! -e "$WORK/rec/5/$old.json" ] && ok "a clip 20 days old is deleted (14 days kept)" || bad "old clip still there"
[ -e "$WORK/rec/5/$new.mp4" ] && ok "a clip 2 days old is kept" || bad "new clip deleted"
echo '{"id":5,"name":"Hall cam","record_motion":true,"record_keep_days":1,"record_cloud":true,"record_cloud_days":30}' > "$WORK/conf.json"; sleep 2.5
[ ! -e "$WORK/rec/5/$new.mp4" ] && ok "and goes when the camera's days are cut to 1" || bad "keep_days 1 did not prune"
echo '{"id":5,"name":"Hall cam","record_motion":true,"record_keep_days":14,"record_cloud":true,"record_cloud_days":30}' > "$WORK/conf.json"

echo "== 4b. the cloud copy, on its own days =="
oldkey=cams/genkan/5/2020-01-01/20200101-000000/seg-1.mp4.age; mkdir -p "$WORK/store/$(dirname "$oldkey")"; echo x > "$WORK/store/$oldkey"
printf '{"k":"%s","t":%s,"c":"20200101-000000"}\n' "${oldkey#cams/}" $(( ($(date +%s) - 40*86400) * 1000 )) >> "$WORK/rec/5/cloud.jsonl"
for _ in $(seq 1 20); do [ ! -e "$WORK/store/$oldkey" ] && break; sleep 0.3; done
[ ! -e "$WORK/store/$oldkey" ] && ! grep -q 20200101-000000 "$WORK/rec/5/cloud.jsonl" && ok "a cloud copy 40 days old is deleted from the store (30 days kept there)" || bad "old cloud copy still there"
grep -q 'del-ok' "$WORK/store.log" && ! grep -q 'del-BAD' "$WORK/store.log" && ok "with a signed delete" || bad "delete signatures: $(grep del- "$WORK/store.log" | head -2)"
[ "$(find "$WORK/store" -name '*.age' | wc -l)" -ge 5 ] && ok "and this week's cloud copies stay" || bad "recent cloud copies went"
gone=$(J 'd["list"][-1]["id"]'); [ -n "$(find "$WORK/store" -path "*/$gone/*" -name '*.age')" ] || gone=$id2
r=$(curl -s "$W/delete?clip=$gone")
[ ! -e "$WORK/rec/5/$gone.mp4" ] && [ -z "$(find "$WORK/store" -path "*/$gone/*" -name '*.age')" ] && case "$r" in *"here and in the cloud"*) true;; *) false;; esac \
  && ok "deleting a clip removes it here and in the cloud" || bad "delete: $r / $(find "$WORK/store" -path "*/$gone/*" | head -2)"
case "$(curl -s "$W/delete?clip=..%2F..%2Fkey")" in *'"ok":false'*) ok "and a name that is not a clip deletes nothing";; *) bad "delete accepted a bad name";; esac
if [ -n "$(find "$WORK/store" -path "*/$id3/*" -name '*.age')" ]; then
  touch "$WORK/store.down"; r=$(curl -s "$W/delete?clip=$id3")
  case "$r" in *"will go as soon as the store answers"*) [ ! -e "$WORK/rec/5/$id3.mp4" ] && ok "a clip deleted while the store is down goes from the box, and says the cloud copy will follow" || bad "box copy left";; *) bad "delete while down: $r";; esac
  rm -f "$WORK/store.down"
  for _ in $(seq 1 20); do [ -z "$(find "$WORK/store" -path "*/$id3/*" -name '*.age')" ] && break; sleep 0.5; done
  [ -z "$(find "$WORK/store" -path "*/$id3/*" -name '*.age')" ] && ! grep -q "$id3" "$WORK/rec/5/cloud.jsonl" && ok "and it does, once the store answers" || bad "cloud copy of a deleted clip stayed: $(find "$WORK/store" -path "*/$id3/*" | wc -l) pieces"
else bad "section 3's clip never reached the store"; fi

echo "== 5. serving a clip =="
id1=$(basename "$f" .mp4); size=$(stat -c %s "$f")
[ "$(curl -s -o /dev/null -w '%{http_code} %{content_type}' "$W/cameras/5/rec/$id1.mp4")" = "200 video/mp4" ] && ok "a clip is served as video" || bad "serve"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'Range: bytes=100-199' "$W/cameras/5/rec/$id1.mp4")" = 206 ] \
  && [ "$(curl -s -H 'Range: bytes=100-199' "$W/cameras/5/rec/$id1.mp4" | wc -c)" = 100 ] && ok "with seeking (a range is answered 206, exactly)" || bad "range"
[ "$(curl -s -o /dev/null -w '%{http_code}' "$W/cameras/5/rec/..%2F..%2Fkey.mp4")" = 404 ] && [ "$(curl -s -o /dev/null -w '%{http_code}' "$W/cameras/5/rec/20261117-999999x.mp4")" = 404 ] \
  && ok "a name that is not a clip, or wanders out of the folder, is refused" || bad "bad names served"

echo "== 6. the pages =="
pg=$(curl -s "$W/page")
case "$pg" in *'id="recs-5"'*"All recordings"*"/cameras/5/recordings?clip=$id1"*) ok "the cameras page shows the latest clips, each opening playback";; *) bad "no recordings strip";; esac
pb=$(curl -s "$W/playback")
case "$pb" in *'id="pbv"'*'aria-label="Previous clip"'*'aria-label="Back 10 seconds"'*'id="pbspeed"'*'id="pball"'*'aria-label="Delete this clip"'*) ok "playback has the player, skip, clip to clip, speed, play all and delete";; *) bad "playback controls";; esac
case "$pb" in *'Kept 14 days on this box, 30 days in the cloud (encrypted)'*'class="pbdays"'*'aria-current="page"'*'id="pbtl"'*) ok "and the day picker, the timeline and both keeping times";; *) bad "playback days/timeline/keep";; esac
case "$pb" in *"\"id\":\"$id1\""*) ok "with the day's clips";; *) bad "playback has no clips";; esac
printf '%s' "$pb" | python3 -c 'import sys,re; print("\n".join(re.findall(r"<script>([\s\S]*?)</script>", sys.stdin.read())))' > "$WORK/pb.js"
[ -s "$WORK/pb.js" ] && node --check "$WORK/pb.js" 2>/dev/null && ok "the playback page's script parses" || bad "playback script: $(node --check "$WORK/pb.js" 2>&1 | head -3)"
case "$(curl -s "$W/playback?day=20200101")" in *"No clips on this day."*) ok "a day with nothing on it says so";; *) bad "empty day";; esac
case "$pg" in *"camSoon('Recording')"*) bad "the record button still says not built";; *) ok "the Record button now opens the recordings";; esac
st=$(curl -s "$W/settings")
case "$st" in *"<h3>Hall cam</h3>"*"Recording"*'name="record_motion" checked'*'name="record_keep_days"'*'value="14"'*'name="record_cloud" checked'*"encrypted on this box first"*'name="record_cloud_days" value="30"'*) ok "settings has recording: on motion, days here, the cloud, days there";; *) bad "settings recording section";; esac

echo "== 6b. the recordings drive is not there =="
mv "$WORK/rec" "$WORK/rec.away"; sleep 2.5
curl -s "$W/motion?on=1" >/dev/null; sleep 3; curl -s "$W/motion?on=0" >/dev/null; sleep 6
[ ! -e "$WORK/rec" ] && ok "a missing recordings folder is not created in its place (that would fill the system disk)" || bad "the folder was recreated: $(ls "$WORK/rec" | head -3)"
case "$(J 'd["status"]["error"]')" in *"missing (is its drive plugged in?)"*) ok "and the page is told the drive is missing";; *) bad "no missing-drive error: $(J 'd["status"]')";; esac
mv "$WORK/rec.away" "$WORK/rec"; sleep 2.5
[ -z "$(J 'd["status"]["error"]')" ] && ok "plugged back in, the error clears by itself" || bad "error stuck: $(J 'd["status"]["error"]')"

echo "== 6c. the stream drops or stalls =="
# A restarted stream takes a few seconds to make its first piece (ffmpeg reads
# the start of the stream to learn what is in it), so each step waits for one.
fresh(){ local n; for _ in $(seq 1 24); do n=$(ls "$WORK/spool/5" 2>/dev/null | sort | tail -1 | sed -n 's/^seg-\([0-9]*\)\.mp4$/\1/p')
         [ -n "$n" ] && [ $(( $(date +%s) - n )) -le 2 ] && return 0; sleep 0.5; done; return 1; }
n0=$(wc -l < "$WORK/g2r.log"); touch "$WORK/g2r.log.drop"
for _ in $(seq 1 17); do [ "$(wc -l < "$WORK/g2r.log")" -gt "$n0" ] && break; sleep 0.5; done
[ "$(wc -l < "$WORK/g2r.log")" -gt "$n0" ] && fresh && ok "the hub hanging up mid-stream (no clean end) is noticed at once, and recording carries on" || bad "no reconnect after a hang-up"
n0=$(wc -l < "$WORK/g2r.log"); touch "$WORK/g2r.log.stall"
for _ in $(seq 1 36); do [ "$(wc -l < "$WORK/g2r.log")" -gt "$n0" ] && break; sleep 0.5; done
[ "$(wc -l < "$WORK/g2r.log")" -gt "$n0" ] && ok "a stream that goes quiet but stays open is restarted by the watchdog" || bad "a stalled stream was never restarted"
fresh && ok "and pieces are being made again" || bad "no fresh pieces after the restart ($(ls "$WORK/spool/5" | tail -2 | tr '\n' ' ')now $(date +%s))"

echo "== 6d. loose ends: a clip cut off by a restart, a clip that will not join, a read that fails =="
base=$(( $(date +%s) - 300 )); oid=$(date -d "@$base" +%Y%m%d-%H%M%S); od="$WORK/rec/5/$oid.parts"; mkdir "$od"
ffmpeg -hide_banner -loglevel error -i "$f" -c copy -f segment -segment_time 1 -reset_timestamps 1 -segment_format mp4 \
  -segment_format_options movflags=+frag_keyframe+empty_moov+default_base_moof "$od/x%03d.mp4"
i=0; for x in "$od"/x*.mp4; do mv "$x" "$od/seg-$((base + i)).mp4"; i=$((i+1)); done
printf '{"camera":5,"start":%s000,"what":"movement","pieces":%s,"cloud":false}' "$base" "$i" > "$WORK/rec/5/$oid.json"
for _ in $(seq 1 20); do [ -e "$WORK/rec/5/$oid.mp4" ] && [ ! -e "$od" ] && break; sleep 0.5; done
[ -e "$WORK/rec/5/$oid.mp4" ] && [ ! -e "$od" ] && [ "$(curl -s "$W/list" | python3 -c "import json,sys; print([c['ready'] for c in json.load(sys.stdin)['list'] if c['id']=='$oid'])")" = "[True]" ] \
  && ok "pieces left by a dashboard restart mid-clip are joined into a clip you can watch" || bad "orphan not joined: $(ls "$WORK/rec/5" | grep "$oid" | tr '\n' ' ')"
bid=$(date -d "@$((base + 60))" +%Y%m%d-%H%M%S); mkdir "$WORK/rec/5/$bid.parts"; echo junk > "$WORK/rec/5/$bid.parts/seg-$((base + 60)).mp4"
sleep 6
[ -d "$WORK/rec/5/$bid.parts" ] && [ ! -e "$WORK/rec/5/$bid.mp4" ] && [ ! -e "$WORK/rec/5/$bid.mp4.tmp" ] && alive \
  && ok "pieces that will not join are left alone after a few tries, and nothing crashes" || bad "junk pieces: $(ls "$WORK/rec/5" | grep "$bid" | tr '\n' ' ')"
rm -rf "${WORK:?}/rec/5/$bid.parts"
big=$(date -d "@$((base + 180))" +%Y%m%d-%H%M%S); head -c 30000000 /dev/zero > "$WORK/rec/5/$big.mp4"
for _ in 1 2 3 4; do curl -s -o /dev/null --limit-rate 50k --max-time 1 "$W/cameras/5/rec/$big.mp4"; done; sleep 1.5
open=$(ls -l "/proc/$RUNPID/fd" 2>/dev/null | grep -c "$big.mp4")
[ "$open" = 0 ] && alive && ok "a browser seeking away mid-clip leaves no file open" || bad "$open files left open after aborted plays"
rm -f "$WORK/rec/5/$big.mp4"
did=$(date -d "@$((base + 120))" +%Y%m%d-%H%M%S); mkdir "$WORK/rec/5/$did.mp4"
curl -s -o /dev/null --max-time 3 "$W/cameras/5/rec/$did.mp4"; sleep 0.5
alive && ok "a clip that cannot be read (the drive pulled mid-play) does not take the dashboard down" || bad "the dashboard died on a read error: $(tail -3 "$WORK/run.log")"
rmdir "$WORK/rec/5/$did.mp4"

echo "== 7. switched off =="
echo '{"id":5,"name":"Hall cam","record_motion":false,"record_keep_days":14,"record_cloud":false,"record_cloud_days":30}' > "$WORK/conf.json"
sleep 2.5; : > "$WORK/g2r.log"; sleep 6.5
[ ! -s "$WORK/g2r.log" ] && [ "$(J 'd["status"]["on"]')" = False ] && ok "recording off stops pulling the stream" || bad "still pulling: $(J 'd["status"]')"
[ -e "$WORK/rec/5/$id1.mp4" ] && ok "and the clips already made stay until their days are up" || bad "clips deleted on switch off"

echo "== 8. deploy.sh makes the recordings folder only on a drive of its own =="
# The block between the markers in deploy.sh, run as it is against stand-in
# folders. An unplugged drive leaves its mount point behind as an empty folder
# on the system disk, so "the parent is there" must not be enough.
DEPLOY_BLOCK=$(sed -n '/^# >>> recordings folder$/,/^# <<< recordings folder$/p' "$R/deploy.sh")
rundeploy(){ mkdir -p "$WORK/fakerepo"; printf 'GENKAN_RECORDINGS_DIR=%s\n' "$1" > "$WORK/fakerepo/config.env"
             ( R="$WORK/fakerepo"; SUDO_USER=$(id -un); eval "$DEPLOY_BLOCK" ) 2>&1; }
dev(){ stat -c %d "$1"; }
SYS=$(mktemp -d -p /var/tmp genkan-rectest.XXXXXX); OTHER=""
for d in "$WORK" /dev/shm "${XDG_RUNTIME_DIR:-}"; do [ -n "$d" ] && [ -d "$d" ] && [ -w "$d" ] && [ "$(dev "$d")" != "$(dev /)" ] && { OTHER=$(mktemp -d -p "$d"); break; }; done
if [ -z "$DEPLOY_BLOCK" ]; then bad "the recordings block is gone from deploy.sh (markers missing)"
elif [ -z "$OTHER" ] || [ "$(dev "$SYS")" != "$(dev /)" ]; then echo "  SKIP  this box has no writable folder on another drive, or /var/tmp is not on the system disk"
else
  mkdir -p "$OTHER/drive"; out=$(rundeploy "$OTHER/drive/genkan-recordings")
  [ "$(stat -c '%a %U' "$OTHER/drive/genkan-recordings" 2>/dev/null)" = "700 $(id -un)" ] && ok "on a drive of its own it is made, readable by the dashboard's user only" || bad "not made on its own drive: $out"
  out=$(rundeploy "$SYS/mnt-unplugged/genkan-recordings")
  case "$out" in *"is not there"*) [ ! -e "$SYS/mnt-unplugged" ] && ok "a drive folder that is not there is left alone, with a warning" || bad "made a missing parent";; *) bad "no warning for a missing parent: $out";; esac
  mkdir "$SYS/mnt-unplugged"; out=$(rundeploy "$SYS/mnt-unplugged/genkan-recordings")
  case "$out" in *"on the system disk"*) [ ! -e "$SYS/mnt-unplugged/genkan-recordings" ] && ok "an empty mount point on the system disk (the drive unplugged) is not filled, with a warning" || bad "made the folder on the system disk";; *) bad "no warning for the system disk: $out";; esac
  mkdir -m 0755 "$SYS/mnt-unplugged/genkan-recordings"; out=$(rundeploy "$SYS/mnt-unplugged/genkan-recordings")
  [ "$(stat -c %a "$SYS/mnt-unplugged/genkan-recordings")" = 700 ] && [ -z "$out" ] && ok "a folder a parent made there on purpose is kept, and closed to others" || bad "an existing folder: $out"
fi
rm -rf "${SYS:?}"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
