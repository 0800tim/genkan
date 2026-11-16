#!/usr/bin/env bash
# genkan:summary=The public demo is built by the real reseed, runs as the household's roles, and limits each visitor's writes.
#
# The demo takes writes from anybody on the internet, on purpose, and is reset
# nightly by demo/reseed.sh. Until 2026-10-17 both of its servers connected as
# the postgres superuser and nothing limited how much one visitor could write
# (docs/SECURITY-REVIEW-2026-10.md, open item 3). This proves:
#
#   1. demo/reseed.sh, the real script, builds the demo database from nothing
#   2. the dashboard logs in as kids_app and the portal as kids_portal, neither
#      a superuser, neither able to run a program, read a file or make a table
#   3. every page still works on those roles, and the writes the demo invites
#      (approve a job, note an alert, set a goal, pass a quiz, offer a job) land
#   4. in demo mode each visitor (cf-connecting-ip) has a budget of POSTs, the
#      whole demo has a ceiling, and a GET is never refused
#   5. at home (no GENKAN_DEMO) there is no limit and the header means nothing
#   6. an oversized body is refused and the dashboard carries on
#
# IT NEVER TOUCHES THE LIVE DEMO OR THE HOUSEHOLD. Its own Postgres container
# (reseed.sh is pointed at it with DEMO_DB_CONTAINER), its own loopback ports,
# and `docker` switched off for the servers it starts.
#
#   test/demo-test.sh        sudo not required. Needs docker (postgres:16), node, curl, python3.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
C="genkan-demotest-db-$$"
case "$C" in genkan-demo-db) echo "REFUSING: that is the live demo's database"; exit 1;; esac
BASE=$(( 41000 + $$ % 8000 )); DBP=$BASE; DP=$((BASE+1)); PP=$((BASE+2)); LP=$((BASE+3)); HP=$((BASE+4)); LPP=$((BASE+5)); HPP=$((BASE+6))
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
PIDS=()
cleanup(){
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  docker rm -f "$C" >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$C" psql -U postgres -d genkan_demo -tAc "$1" </dev/null; }
# as <role> <sql>: run SQL logged in as that role, over TCP with its password
as(){ docker exec -i -e PGPASSWORD=demo "$C" psql -h 127.0.0.1 -U "$1" -d genkan_demo -tAc "$2" </dev/null 2>&1; }
mkdir -p "$WORK/nodocker"
printf '#!/bin/sh\necho "demo-test: docker is switched off for this server" >&2; exit 1\n' > "$WORK/nodocker/docker"
chmod +x "$WORK/nodocker/docker"

echo "== 1. the real reseed, into a throwaway demo database =="
docker run -d --name "$C" -e POSTGRES_PASSWORD=demotest -e POSTGRES_DB=genkan_demo -e TZ=Pacific/Auckland \
  -p "127.0.0.1:$DBP:5432" postgres:16 >/dev/null || { echo "could not start postgres:16"; exit 1; }
# Over TCP: the image's first-run set-up answers on its socket, then restarts.
for _ in $(seq 1 90); do docker exec "$C" pg_isready -h 127.0.0.1 -U postgres -d genkan_demo >/dev/null 2>&1 && break; sleep 1; done
out=$(DEMO_DB_CONTAINER="$C" bash "$R/demo/reseed.sh" </dev/null 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q "==> done" <<<"$out" && ok "demo/reseed.sh builds the demo from nothing" \
  || { bad "reseed failed (rc $rc): $(tail -3 <<<"$out")"; echo; echo "passed $pass, failed $fail"; exit 1; }
grep -Eq "loaded +grants.sql" <<<"$out" && ok "and loads every schema file and grants.sql through load.sh" || bad "grants.sql not loaded: $(tail -3 <<<"$out")"
[ "$(sql "SELECT count(*) FROM children")" -gt 3 ] && ok "the made-up family is there" || bad "no demo family"
out=$(DEMO_DB_CONTAINER="$C" bash "$R/demo/reseed.sh" </dev/null 2>&1)
grep -q "==> done" <<<"$out" && ok "and a second reseed over the first works (it runs nightly)" || bad "second reseed: $(tail -3 <<<"$out")"
# Nothing the seed writes may be dated after now. Today's quiz passes were
# placed at 16:20 plus up to three hours, so before evening a pass could sit
# hours in the future: it rested its bank until long after, and the browser
# suite failed on the days the dice put Rangi's times tables there.
fut=$(sql "SELECT (SELECT count(*) FROM time_events WHERE ts > now()) + (SELECT count(*) FROM quiz_rounds WHERE ts > now())
         + (SELECT count(*) FROM earn_claims WHERE ts > now()) + (SELECT count(*) FROM dns_log WHERE ts > now())")
[ "$fut" = 0 ] && ok "nothing in the demo is dated in the future" || bad "$fut seeded rows are dated after now"

echo "== 2. the roles the demo logs in as =="
for role in kids_app kids_portal; do
  [ "$(as $role "SELECT rolsuper FROM pg_roles WHERE rolname=current_user")" = f ] \
    && ok "$role can log in, and is not a superuser" || bad "$role: $(as $role 'SELECT 1')"
  o=$(as $role "COPY (SELECT 1) TO PROGRAM 'id'")
  grep -qi "permission denied\|must be superuser\|pg_execute_server_program" <<<"$o" && ok "$role cannot run a program on the database server" || bad "$role COPY TO PROGRAM: $o"
  o=$(as $role "SELECT pg_read_file('/etc/hostname')")
  grep -qi "permission denied" <<<"$o" && ok "$role cannot read the server's files" || bad "$role pg_read_file: $o"
  o=$(as $role "CREATE TABLE fill_the_disk(x text)")
  grep -qi "permission denied" <<<"$o" && ok "$role cannot create a table" || bad "$role CREATE TABLE: $o"
done
o=$(as kids_portal "UPDATE children SET name='x' WHERE false")
grep -qi "permission denied" <<<"$o" && ok "the portal's role cannot edit the family" || bad "kids_portal UPDATE children: $o"

echo "== 3. the demo on those roles =="
start_dash(){ # <port> <demo:1|0> [env...]
  local port=$1 demo=$2; shift 2
  env PATH="$WORK/nodocker:$PATH" KIDS_DB_URL="postgres://kids_app:demo@127.0.0.1:$DBP/genkan_demo" \
    BIND=127.0.0.1 PORT=$port DASH_TOKEN=genkan-demo QUIZ_DIR="$R/portal/quizzes" TZ=Pacific/Auckland \
    GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" GW_CONTAINER=genkan-demotest-no-gateway \
    $([ "$demo" = 1 ] && echo GENKAN_DEMO=1) "$@" node "$R/dashboard/server.mjs" >"$WORK/dash-$port.log" 2>&1 &
  PIDS+=($!)
}
start_dash $DP 1
env PATH="$WORK/nodocker:$PATH" KIDS_PORTAL_DB_URL="postgres://kids_portal:demo@127.0.0.1:$DBP/genkan_demo" GENKAN_DEMO=1 \
  BIND=127.0.0.1 PORT=$PP QUIZ_DIR="$R/portal/quizzes" TZ=Pacific/Auckland QUIZ_COOLDOWN_MIN=0 \
  node "$R/dashboard/portal.mjs" >"$WORK/portal.log" 2>&1 & PIDS+=($!)
for p in $DP $PP; do for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$p/" && break; sleep 0.2; done; done
# The child with the fewest quiz minutes today, so the daily cap leaves a round to pass.
KID=$(sql "SELECT c.name FROM children c LEFT JOIN time_events e ON e.child_id=c.id AND e.kind='earn'
             AND e.reason LIKE 'quiz:%' AND e.ts >= CURRENT_DATE
           WHERE c.kind='child' AND c.active GROUP BY c.id, c.name ORDER BY coalesce(sum(e.minutes),0), c.id LIMIT 1")
PGLOG0=$(docker logs "$C" 2>&1 | wc -l)
badp=""
for p in / /live /week /trends /analytics "/analytics?view=log" /earn /devices /family /settings /notify /system "/kid/$(tr 'A-Z' 'a-z' <<<"$KID")"; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$DP$p"); [ "$code" = 200 ] || badp+=" $p=$code"
done
[ -z "$badp" ] && ok "every dashboard page answers as kids_app" || bad "dashboard pages:$badp"
badp=""
for p in / /me /learn /hub /badges /study/times-tables /quiz/times-tables; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PP$p?kid=$KID"); [ "$code" = 200 ] || badp+=" $p=$code"
done
[ -z "$badp" ] && ok "every portal page answers as kids_portal" || bad "portal pages:$badp"

# The writes a visitor is invited to make. Each from its own visitor address,
# so the limit is not what is being tested here.
post(){ # <port> <path> <json> [visitor]
  curl -s -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
       ${4:+-H "cf-connecting-ip: $4"} -d "$3" "http://127.0.0.1:$1$2"; }
cid=$(sql "SELECT id FROM earn_claims WHERE status='pending' ORDER BY id LIMIT 1")
o=$(post $DP /api/claim "{\"id\":$cid,\"decision\":\"approve\"}" 198.51.100.1)
[ "$(sql "SELECT status FROM earn_claims WHERE id=$cid")" = approved ] && ok "approving a job works as kids_app" || bad "approve: $o"
aid=$(sql "SELECT id FROM alerts WHERE NOT acknowledged ORDER BY id LIMIT 1")
o=$(post $DP /api/ack "{\"id\":$aid}" 198.51.100.2)
[ "$(sql "SELECT acknowledged FROM alerts WHERE id=$aid")" = t ] && ok "noting an alert works as kids_app" || bad "ack: $o"
kid_id=$(sql "SELECT id FROM children WHERE name='$KID'")
o=$(post $DP /api/goal "{\"child_id\":$kid_id,\"metric\":\"gaming\",\"direction\":\"at_most\",\"target_min\":321}" 198.51.100.3)
[ "$(sql "SELECT target_min FROM goals WHERE child_id=$kid_id AND metric='gaming'")" = 321 ] && ok "setting a goal works as kids_app" || bad "goal: $o"
o=$(post $DP /api/act '{"cmd":"bonus","who":"'"$KID"'","arg":"15"}' 198.51.100.4)
grep -q "demo" <<<"$o" && ok "a control answers that this is the demo, and runs nothing" || bad "act: $o"
# The portal: a passed quiz, as kids_portal.
e0=$(sql "SELECT count(*) FROM time_events WHERE child_id=$kid_id AND kind='earn'")
python3 - "http://127.0.0.1:$PP" "$KID" "$R/portal/quizzes" <<'PY' >/dev/null 2>"$WORK/quiz.err"
import html, json, re, sys, urllib.request, urllib.parse
P, kid, qdir = sys.argv[1:4]
# The first bank on this child's own list: the seed varies, and a bank that is
# off a child's list offers no round at all.
home = urllib.request.urlopen(f"{P}/?kid={kid}").read().decode()
bank = re.search(r'class="qcard" href="/quiz/([a-z0-9-]+)', home).group(1)
by = {q["prompt"].strip(): q for q in json.load(open(f"{qdir}/{bank}.json"))["questions"]}
s = urllib.request.urlopen(f"{P}/quiz/{bank}?kid={kid}").read().decode()
t = re.search(r'name=t value="([^"]+)"', s)
if not t:
    sys.exit("no round offered: " + re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", re.sub(r"<(style|script|svg).*?</\1>", "", s, flags=re.S)))[:300])
form = {"t": t.group(1)}
for n, p in re.findall(r'<p id="qp(\d+)"[^>]*>(.*?)</p>', s, re.S):
    q = by[re.sub(r"^\d+\.\s*", "", html.unescape(re.sub("<[^>]+>", "", p)).strip())]
    right = q["choices"][q["answer_index"]].strip()
    form[f"q{n}"] = [v for v, l in re.findall(rf'name="q{n}" value="(\d+)" required>([^<]*)', s) if html.unescape(l).strip() == right][0]
urllib.request.urlopen(urllib.request.Request(f"{P}/quiz/submit?kid={kid}", data=urllib.parse.urlencode(form).encode())).read()
PY
e1=$(sql "SELECT count(*) FROM time_events WHERE child_id=$kid_id AND kind='earn'")
[ "$e1" -gt "$e0" ] && ok "passing a quiz on the demo portal pays, as kids_portal" || bad "quiz: $e0 -> $e1 $(head -c 300 "$WORK/quiz.err")"
den=$(grep -ci "permission denied" "$WORK/dash-$DP.log" "$WORK/portal.log" | awk -F: '{s+=$2} END {print s+0}')
pgden=$(docker logs "$C" 2>&1 | tail -n +$((PGLOG0+1)) | grep -c "permission denied" || true)
[ "$den" = 0 ] && [ "$pgden" = 0 ] && ok "and nothing the demo did was refused by the database" \
  || bad "permission denied: $den in the server logs, $pgden in postgres: $(docker logs "$C" 2>&1 | tail -n +$((PGLOG0+1)) | grep -m3 -A1 'permission denied' | grep STATEMENT | cut -c1-160)"

echo "== 4. each visitor's budget, in demo mode =="
start_dash $LP 1 DEMO_POST_MAX=4 DEMO_POST_ALL=10 DEMO_POST_WINDOW_S=3600
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$LP/" && break; sleep 0.2; done
codes=""
for i in 1 2 3 4 5; do
  codes+=$(curl -s -o "$WORK/r$i" -w '%{http_code} ' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
    -H 'cf-connecting-ip: 203.0.113.7' -d '{"cmd":"status"}' "http://127.0.0.1:$LP/api/act")
done
[ "$codes" = "200 200 200 200 429 " ] && ok "a visitor gets four POSTs, and the fifth is refused (429)" || bad "one visitor: $codes"
grep -q "resets every night" "$WORK/r5" && ok "with words the page can show" || bad "429 body: $(cat "$WORK/r5")"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'cf-connecting-ip: 203.0.113.7' "http://127.0.0.1:$LP/")" = 200 ] \
  && ok "the same visitor can still read every page" || bad "GET refused after the limit"
c=$(curl -s -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
    -H 'cf-connecting-ip: 203.0.113.8' -d '{"cmd":"status"}' "http://127.0.0.1:$LP/api/act")
[ "$c" = 200 ] && ok "another visitor is not held back by the first" || bad "second visitor: $c"
# 5 counted so far. A visitor who changes address every time still meets the ceiling.
codes=""
for i in $(seq 1 6); do
  codes+=$(curl -s -o /dev/null -w '%{http_code} ' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
    -H "cf-connecting-ip: 203.0.113.$((20+i))" -d '{"cmd":"status"}' "http://127.0.0.1:$LP/api/act")
done
[ "$codes" = "200 200 200 200 200 429 " ] && ok "a new address every time still meets the demo's ceiling (ten)" || bad "rotating addresses: $codes"
c=$(curl -s -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
    -H "cf-connecting-ip: x'; DROP TABLE children; --" -d '{"cmd":"status"}' "http://127.0.0.1:$LP/api/act")
[ "$c" = 429 ] && ok "a header that is not an address counts against the ceiling like any other" || bad "junk header: $c"

echo "== 4b. the same budget on the demo portal =="
# portal <port> <demo:1|0> [env...]
start_portal(){ local port=$1 demo=$2; shift 2
  env PATH="$WORK/nodocker:$PATH" KIDS_PORTAL_DB_URL="postgres://kids_portal:demo@127.0.0.1:$DBP/genkan_demo" \
    BIND=127.0.0.1 PORT=$port QUIZ_DIR="$R/portal/quizzes" TZ=Pacific/Auckland \
    $([ "$demo" = 1 ] && echo GENKAN_DEMO=1) "$@" node "$R/dashboard/portal.mjs" >"$WORK/portal-$port.log" 2>&1 &
  PIDS+=($!); for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$port/signin" && break; sleep 0.2; done; }
start_portal $LPP 1 DEMO_POST_MAX=3 DEMO_POST_ALL=6
codes=""
for i in 1 2 3 4; do
  codes+=$(curl -s -o "$WORK/p$i" -w '%{http_code} ' -H 'cf-connecting-ip: 203.0.113.7' -d 'child=1&pin=0000' "http://127.0.0.1:$LPP/signin")
done
[ "$codes" = "200 200 200 429 " ] && ok "a portal visitor gets three POSTs, and the fourth is refused (429)" || bad "portal visitor: $codes"
grep -q "a lot of goes" "$WORK/p4" && grep -q 'lang="en-NZ"' "$WORK/p4" && ok "with a page a child can read, not an error" || bad "portal 429 page: $(head -c 200 "$WORK/p4")"
c=$(curl -s -o /dev/null -w '%{http_code}' -H 'cf-connecting-ip: 203.0.113.8' -d 'child=1&pin=0000' "http://127.0.0.1:$LPP/signin")
[ "$c" = 200 ] && ok "another visitor is not held back by the first" || bad "second portal visitor: $c"
codes=""
for i in 1 2 3; do codes+=$(curl -s -o /dev/null -w '%{http_code} ' -H "cf-connecting-ip: 203.0.113.$((30+i))" -d 'child=1&pin=0000' "http://127.0.0.1:$LPP/signin"); done
[ "$codes" = "200 200 429 " ] && ok "and new addresses meet the portal's own ceiling" || bad "portal ceiling: $codes"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H 'cf-connecting-ip: 203.0.113.7' "http://127.0.0.1:$LPP/signin")" = 200 ] \
  && ok "a GET is never refused" || bad "portal GET refused after the limit"

echo "== 5. at home there is no limit, and the header means nothing =="
mkdir -p "$WORK/bin"; printf '#!/bin/sh\necho "home: $*"\n' > "$WORK/bin/genkan"; chmod +x "$WORK/bin/genkan"
start_dash $HP 0 KIDNET="$WORK/bin/genkan" DEMO_POST_MAX=1 DEMO_POST_ALL=1 GENKAN_ROOT="$WORK"
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$HP/" && break; sleep 0.2; done
codes=""
for i in 1 2 3 4; do
  codes+=$(curl -s -o /dev/null -w '%{http_code} ' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
    -H 'cf-connecting-ip: 203.0.113.7' -d '{"cmd":"status"}' "http://127.0.0.1:$HP/api/act")
done
[ "$codes" = "200 200 200 200 " ] && ok "four POSTs at home, with the demo's limit set to one, all go through" || bad "household mode: $codes"
start_portal $HPP 0 DEMO_POST_MAX=1 DEMO_POST_ALL=1
codes=""
for i in 1 2 3 4; do codes+=$(curl -s -o /dev/null -w '%{http_code} ' -H 'cf-connecting-ip: 203.0.113.7' -d 'child=1&pin=0000' "http://127.0.0.1:$HPP/signin"); done
[ "$codes" = "200 200 200 200 " ] && ok "and the household's portal has no limit either" || bad "household portal: $codes"

echo "== 6. an oversized body =="
head -c 300000 /dev/zero | tr '\0' 'a' > "$WORK/big"
c=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
    -H 'cf-connecting-ip: 198.51.100.99' --data-binary @"$WORK/big" "http://127.0.0.1:$DP/api/act")
case "$c" in 400|000) ok "a 300 kB control body is cut off (curl saw $c)";; *) bad "300 kB body: HTTP $c";; esac
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$DP/")" = 200 ] && ok "and the dashboard carries on" || bad "dashboard down after a big body"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
