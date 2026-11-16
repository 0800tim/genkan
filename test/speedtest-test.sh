#!/usr/bin/env bash
# genkan:summary=Proves the speed test cannot be used to spend the household's connection.
#
# Every device on the island can reach the speed test, including one that is
# out of time or in bed. /internet made the gateway fetch 25 MB from the
# internet on every request, and the streams ran for as long as the device
# kept them open. This suite runs the real speedtest/server.mjs on loopback,
# with a local stand-in for the internet that counts how often it is asked:
#
#   1. ten /internet requests at once cause ONE fetch, and all ten get a speed
#   2. another request inside two minutes gets that same answer, marked cached
#   3. a download stream ends by itself at the time limit
#   4. the page still loads
#
# Nothing here leaves the machine: the stand-in upstream is on 127.0.0.1.
#
#   sudo not required. Needs node, curl and python3.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
for _t in node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
PORT=$(( 25000 + $$ % 9000 )); UP=$(( PORT + 1 ))
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
PIDS=()
cleanup(){ for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done; rm -rf "$WORK"; }
trap cleanup EXIT

# The stand-in internet: 2 MB per request, a little slowly, and a tally.
cat > "$WORK/up.py" <<'PY'
import http.server, sys, time
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        open(sys.argv[2], "a").write("hit\n")
        self.send_response(200); self.send_header("content-length", str(2 * 1024 * 1024)); self.end_headers()
        for _ in range(8): self.wfile.write(b"x" * 262144); time.sleep(0.1)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 -I "$WORK/up.py" "$UP" "$WORK/hits" & PIDS+=($!)
BIND=127.0.0.1 PORT=$PORT UPSTREAM_TEST_URL="http://127.0.0.1:$UP/down" SPEEDTEST_STREAM_MAX_S=3 \
  node "$R/speedtest/server.mjs" >"$WORK/st.log" 2>&1 & PIDS+=($!)
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/ping" && break; sleep 0.2; done
hits(){ [ -f "$WORK/hits" ] && grep -c hit "$WORK/hits" || echo 0; }

echo "== the speed test on 127.0.0.1:$PORT, a stand-in internet on :$UP =="
curl -s "http://127.0.0.1:$PORT/" | grep -q 'id="gofab"' && ok "the page loads" || bad "the page did not load"

reqs=()
for i in $(seq 1 10); do curl -s "http://127.0.0.1:$PORT/internet" -o "$WORK/i$i" & reqs+=($!); done
wait "${reqs[@]}"
[ "$(hits)" = 1 ] && ok "ten /internet requests at once fetch from the internet once" || bad "ten requests made $(hits) fetches"
n=$(grep -l '"mbps":[0-9]' "$WORK"/i* 2>/dev/null | wc -l)
[ "$n" = 10 ] && ok "and all ten get a speed back" || bad "only $n of ten got a speed: $(head -c 200 "$WORK/i1")"

curl -s "http://127.0.0.1:$PORT/internet" -o "$WORK/again"
[ "$(hits)" = 1 ] && grep -q '"cached":true' "$WORK/again" && ok "another request inside two minutes gets the last answer, marked cached" \
  || bad "a request inside two minutes: $(hits) fetches, $(cat "$WORK/again")"

start=$(date +%s)
curl -s --max-time 30 -o /dev/null -w '%{size_download}' "http://127.0.0.1:$PORT/download" > "$WORK/dl"
took=$(( $(date +%s) - start ))
[ "$took" -le 8 ] && [ "$(cat "$WORK/dl")" -gt 0 ] && ok "a download stream ends by itself at its limit (${took}s)" \
  || bad "a download stream ran ${took}s"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
