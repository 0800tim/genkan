#!/usr/bin/env bash
# genkan:summary=Proves every dashboard control is behind the token, and that another web site cannot press one.
#
# The parent dashboard's controls are POSTs under /api/. Two promises:
#
#   1. WITH DASH_TOKEN SET, EVERY ONE NEEDS IT. The gate used to be a list of
#      routes, and /api/notify (where alerts go) was missing from it.
#   2. ANOTHER WEB SITE CANNOT PRESS ONE, token or not. A browser on the tailnet
#      will carry a cross-site form POST to the dashboard's port, and the
#      dashboard parses a body whatever its content type says. Without a token
#      (the default) that was the whole of the defence.
#
# IT NEVER TOUCHES THE HOUSEHOLD. Its own database, and the dashboard runs with
# GENKAN_DEMO=1, which stops every control at runKidnet/runTool before anything
# is executed: even a request that got through could change nothing real.
#
#   sudo not required. Needs docker, node, curl and a running postgres container
#   publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_dashauth_test_$$"
ROLE="genkan_dashauth_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
TOKEN="dash-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
P1=$(( 20000 + $$ % 20000 )); P2=$(( P1 + 1 ))
for _t in docker node curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
PIDS=()
cleanup(){
  # By PID only: this box runs other people's node servers.
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== a throwaway database, two throwaway dashboards =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $ROLE"; exit 1; }

start(){ # start <port> <token or empty>
  KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DEMO=1 GENKAN_DB="$DB" \
    BIND=127.0.0.1 PORT=$1 DASH_TOKEN="$2" KIDNET=/bin/false \
    node "$R/dashboard/server.mjs" >"$WORK/dash-$1.log" 2>&1 &
  PIDS+=($!)
  for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$1/" && return 0; sleep 0.2; done
  return 1
}
start "$P1" "$TOKEN" && ok "dashboard with a token on :$P1" || { bad "dashboard with a token did not start"; tail -5 "$WORK/dash-$P1.log"; exit 1; }
start "$P2" ""       && ok "dashboard without a token on :$P2" || { bad "dashboard without a token did not start"; tail -5 "$WORK/dash-$P2.log"; exit 1; }

code(){ local port=$1 path=$2; shift 2; curl -s -o /dev/null -w '%{http_code}' -X POST "$@" --data '{}' "http://127.0.0.1:$port$path"; }

echo "== 1. with DASH_TOKEN set, every control needs it =="
# Every POST route the server has, read from the source, so a route added later
# is checked without anybody remembering to add it here.
# Hyphens too: until 2026-10-20 this read [a-z]+ only, so /api/bank-import and
# /api/goal-proposal were never in the list and their token was never tested.
mapfile -t ROUTES < <(grep -oE 'req\.url === "/api/[a-z-]+"' "$R/dashboard/server.mjs" | grep -oE '/api/[a-z-]+' | sort -u)
for want in /api/bank-import /api/goal-proposal; do
  [[ " ${ROUTES[*]} " == *" $want "* ]] && ok "the route list includes $want" || bad "the route list misses $want"
done
[ "${#ROUTES[@]}" -ge 15 ] && ok "found ${#ROUTES[@]} API routes in server.mjs" || bad "found only ${#ROUTES[@]} API routes"
open=()
for r in "${ROUTES[@]}"; do [ "$(code "$P1" "$r")" = 403 ] || open+=("$r"); done
[ "${#open[@]}" = 0 ] && ok "all ${#ROUTES[@]} refuse a POST without the token" || bad "open without the token: ${open[*]}"
[ "$(code "$P1" /api/notify)" = 403 ] && ok "/api/notify in particular (it was missed once)" || bad "/api/notify is open"
c=$(code "$P1" /api/ack -H "x-dash-token: $TOKEN" -H 'content-type: application/json')
[ "$c" != 403 ] && ok "with the token, a control is let through ($c)" || bad "the right token was refused"
[ "$(code "$P1" /api/ack -H 'x-dash-token: wrong')" = 403 ] && ok "a wrong token is refused" || bad "a wrong token got through"
[ "$(code "$P1" /api/nosuchthing)" = 403 ] && ok "an /api/ path nobody wrote yet is gated too" || bad "an unknown /api/ POST was not gated"

echo "== 2. another web site cannot press a control =="
c=$(code "$P2" /api/ack -H 'content-type: text/plain' -H 'origin: https://evil.example')
[ "$c" = 403 ] && ok "a cross-site text/plain POST is refused (no token set)" || bad "a cross-site POST got through ($c)"
c=$(code "$P2" /api/ack -H 'sec-fetch-site: cross-site')
[ "$c" = 403 ] && ok "Sec-Fetch-Site: cross-site is refused" || bad "Sec-Fetch-Site: cross-site got through ($c)"
c=$(code "$P2" /api/ack -H 'origin: null')
[ "$c" = 403 ] && ok "Origin: null (a sandboxed frame) is refused" || bad "Origin: null got through ($c)"
c=$(code "$P1" /api/ack -H "x-dash-token: $TOKEN" -H 'origin: https://evil.example')
[ "$c" = 403 ] && ok "cross-site is refused even carrying the token" || bad "cross-site with the token got through ($c)"
c=$(code "$P2" /api/ack -H 'content-type: application/json' -H "origin: http://127.0.0.1:$P2" -H 'sec-fetch-site: same-origin')
[ "$c" != 403 ] && ok "the dashboard's own page is let through ($c)" || bad "a same-origin POST was refused"
c=$(code "$P2" /api/ack -H 'content-type: application/json')
[ "$c" != 403 ] && ok "a POST with no Origin (the CLI, curl) is let through ($c)" || bad "a POST with no Origin was refused"

echo "== 3. a child's words never become markup on a parent's page =="
# A child names their own device, and so its DHCP hostname, and can look up any
# name they like. Both land on the parent's dashboard, which is the one page
# that can press every control. Plant markup in each, fetch every page, and the
# raw markup must appear nowhere: not in the HTML, not in an inline script.
X='</script><x-genkan-probe>'
dbq(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }
dbq "INSERT INTO children(name,age,kind) VALUES ('xtest-kid',10,'child');
     INSERT INTO devices(child_id,mac,reserved_ip,hostname,vendor,present_at,active_at)
       SELECT id,'02:00:00:00:00:b1','192.168.60.201','$X','$X',now(),now() FROM children WHERE name='xtest-kid';
     INSERT INTO devices(mac,reserved_ip,hostname) VALUES ('02:00:00:00:00:b2','192.168.60.202','$X');
     INSERT INTO dns_log(device_id,client_ip,domain,category,action)
       SELECT d.id,'192.168.60.201','$X.example','gaming',a FROM devices d, (VALUES ('allowed'),('blocked')) v(a)
        WHERE d.mac='02:00:00:00:00:b1';
     INSERT INTO alerts(child_id,device_id,severity,category,domain,detail)
       SELECT c.id,d.id,'warn','tor','$X.example','$X' FROM children c JOIN devices d ON d.child_id=c.id
        WHERE c.name='xtest-kid';" >/dev/null
[ "$(dbq "SELECT count(*) FROM devices WHERE hostname='$X'")" = 2 ] && ok "markup planted in hostnames, vendor, lookups and an alert" \
  || bad "could not plant the markup"
PAGES=(/ /live /week /trends /analytics "/analytics?view=log" /earn /devices /family /settings /notify /system /kid/xtest-kid)
raw=(); unread=(); shown=()
for p in "${PAGES[@]}"; do
  if ! curl -s -f -o "$WORK/page" "http://127.0.0.1:$P2$p"; then unread+=("$p"); continue; fi
  grep -q '<x-genkan-probe' "$WORK/page" && raw+=("$p")
  grep -q -E '&lt;x-genkan-probe|\\u003cx-genkan-probe' "$WORK/page" && shown+=("$p")
done
[ "${#unread[@]}" = 0 ] && ok "all ${#PAGES[@]} pages served" || bad "pages that did not load: ${unread[*]}"
[ "${#raw[@]}" = 0 ] && ok "the markup is escaped on every page" || bad "raw markup on: ${raw[*]}"
# A check that passes because the planted rows were never shown proves nothing.
for p in /devices /kid/xtest-kid; do
  [[ " ${shown[*]} " == *" $p "* ]] && ok "$p really did show the planted markup, escaped" \
    || bad "$p never showed the planted rows, so it was not tested"
done
echo "    (escaped markup seen on: ${shown[*]})"

echo "== 4. a gateway that will not listen does not take the dashboard down =="
# The live wire pipes its counting rules into `docker exec -i genkan-gw nft -f -`.
# When the gateway is down, docker exits before reading them, the write fails
# with EPIPE, and nothing caught it: on 2026-10-20 the browser suite watched
# the whole dashboard die on its Right now page. A megabyte is more than a pipe
# holds, so the old code fails this every time rather than by luck.
out=$(R="$R" timeout 30 node --input-type=module -e '
const { runCmd } = await import(`file://${process.env.R}/dashboard/live.mjs`);
const r = await runCmd("sh", ["-c", "exit 3"], 5000, "x".repeat(1 << 20));
console.log(r.ok ? "ran" : "refused, and still running");' 2>&1)
[ "$out" = "refused, and still running" ] && ok "a command that will not read its input is a failed read, not a crash" \
  || bad "the dashboard's command runner: $(tail -3 <<<"$out")"

echo
echo "dashboard-auth: $pass passed, $fail failed"
[ "$fail" = 0 ]
