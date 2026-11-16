#!/usr/bin/env bash
# genkan:summary=Proves the kids' portal knows who is asking: device, PIN, preview token and the PIN lockout.
#
# The portal is the one Genkan surface a child can talk back to, and the
# children it serves are its most motivated testers. Three promises are checked
# here by talking to a real portal over HTTP, because each was written down
# (docs/KIDS-PORTAL.md section 5) and none had a test until 2026-10-15:
#
#   1. WHO A REQUEST IS. A device is its reserved address. ?kid= names nobody
#      unless the caller holds the dashboard's preview token, and that must hold
#      while a parent is previewing at the same moment: the token used to live
#      in a module variable that a concurrent request could read.
#   2. A PIN UNLOCKS READING, NEVER EARNING. A child signed in on somebody
#      else's device sees their record and still cannot claim a job.
#   3. THE PIN LOCKOUT HOLDS UNDER PARALLEL GUESSES. Ten wrong PINs per address
#      per fifteen minutes. The check used to read the count before any guess
#      was written down, so thirty guesses sent at once all got through.
#
# IT NEVER TOUCHES THE HOUSEHOLD DATABASE. It builds its own, loads the real
# schema into it, invents two children, and starts its own copy of
# dashboard/portal.mjs on a loopback port against that database. Different
# loopback addresses (127.0.0.2 and up) play the parts of different devices.
#
#   sudo not required. Needs docker, node, curl and a running postgres container
#   publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_portal_test_$$"
ROLE="genkan_portal_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
PORT=$(( 20000 + $$ % 20000 ))
TOKEN="preview-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
for _t in docker node curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done

# The one line that matters if somebody edits this file later.
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }
WORK=$(mktemp -d)
PORTAL_PID=""; DASH_PID=""
DROLE="genkan_portal_dash_$$"
cleanup(){
  # By PID only: this box runs other people's node servers.
  [ -n "$PORTAL_PID" ] && kill "$PORTAL_PID" 2>/dev/null && wait "$PORTAL_PID" 2>/dev/null
  [ -n "$DASH_PID" ] && kill "$DASH_PID" 2>/dev/null && wait "$DASH_PID" 2>/dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $DROLE;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "== a throwaway database, a throwaway portal =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
# The portal has its own role, kids_portal (config/db/grants.sql), so the test
# role is kids_portal's grants and nothing more: every check below then also
# proves the role is enough for the portal to do its job. A test that ran as
# postgres would pass a portal that could not read its own tables at home.
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_portal;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $ROLE"; exit 1; }

# Ana owns the device at 127.0.0.1 and has PIN 4826. Ben has no device.
SALT=feedface0123
HASH=$(printf '%s:%s' "$SALT" 4826 | sha256sum | cut -d' ' -f1)
psql "INSERT INTO children(name,age,kind) VALUES ('portaltest-ana',10,'child'),('portaltest-ben',8,'child');
      UPDATE children SET portal_pin='$SALT:$HASH' WHERE name='portaltest-ana';
      INSERT INTO devices(mac,reserved_ip,child_id,label)
        SELECT '02:00:00:00:00:a1','127.0.0.1',id,'ana-tablet' FROM children WHERE name='portaltest-ana';" >/dev/null
ANA=$(psql "SELECT id FROM children WHERE name='portaltest-ana'")
[ -n "$ANA" ] && ok "two invented children, one device" || { bad "could not seed the family"; exit 1; }

# Every real bank, plus one written by a hostile stranger: markup in the title,
# every prompt, choice and explanation. Banks arrive as community packages, so
# the portal must treat every word in one as text.
mkdir -p "$WORK/quizzes"; cp "$R"/portal/quizzes/*.json "$WORK/quizzes/"
python3 - "$R/portal/quizzes/astronomy.json" "$WORK/quizzes/xss-probe.json" <<'PY'
import json, sys
X = '</script><x-genkan-probe>'
d = json.load(open(sys.argv[1]))
d["id"], d["title"], d["emoji"] = "xss-probe", "Stars " + X, "⭐"
d["source_note"] = X
for q in d["questions"]:
    q["prompt"] += " " + X
    q["choices"] = [c + " " + X for c in q["choices"]]
    q["explanation"] = q.get("explanation", "") + " " + X
json.dump(d, open(sys.argv[2], "w"))
PY

# Twelve banks for section 7, each a copy of a real one paying 7 minutes a
# pass, with the right choice of every question saying RIGHT so a round can be
# answered perfectly from the page alone.
python3 - "$R/portal/quizzes/astronomy.json" "$WORK/quizzes" <<'PY'
import json, sys
src = json.load(open(sys.argv[1]))
for i in range(1, 13):
    d = json.loads(json.dumps(src))
    d["id"], d["title"], d["minutes_per_pass"] = f"earn-probe-{i}", f"Earn probe {i}", 7
    for q in d["questions"]:
        q["choices"] = ["RIGHT" if k == q["answer_index"] else f"wrong {k}" for k in range(len(q["choices"]))]
    json.dump(d, open(f"{sys.argv[2]}/earn-probe-{i}.json", "w"))
PY

KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" BIND=127.0.0.1 PORT=$PORT \
  QUIZ_DIR="$WORK/quizzes" PORTAL_PREVIEW_TOKEN="$TOKEN" node "$R/dashboard/portal.mjs" >"$WORK/portal.log" 2>&1 &
PORTAL_PID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.2; done
curl -s -o /dev/null "http://127.0.0.1:$PORT/" && ok "portal answering on 127.0.0.1:$PORT" \
  || { bad "portal did not start"; tail -5 "$WORK/portal.log"; exit 1; }

# get <source-address> <path> [curl args...]
get(){ local src=$1 p=$2; shift 2; curl -s --interface "$src" "$@" "http://127.0.0.1:$PORT$p"; }

echo "== 1. who a request is =="
get 127.0.0.1 / | grep -q "portaltest-ana" && ok "Ana's device is Ana" || bad "Ana's device did not show Ana"
body=$(get 127.0.0.2 "/?kid=portaltest-ben")
if grep -q "portaltest-ben" <<<"$body"; then bad "an unknown device named Ben with ?kid= and saw his page"
else ok "?kid= without the token names nobody"; fi
get 127.0.0.2 "/?kid=portaltest-ben&preview=$TOKEN" | grep -q "portaltest-ben" \
  && ok "?kid= with the preview token shows Ben" || bad "the preview token did not work"

# The race. Two hundred requests at once: half are a parent previewing Ben with
# the token, half are a stranger asking for Ben without it. Not one of the
# stranger's pages may be Ben's.
for i in $(seq 1 100); do
  get 127.0.0.2 "/?kid=portaltest-ben&preview=$TOKEN" -o "$WORK/p$i" &
  get 127.0.0.3 "/?kid=portaltest-ben" -o "$WORK/s$i" &
done
wait_bg(){ for j in $(jobs -p); do [ "$j" = "$PORTAL_PID" ] || wait "$j"; done; }
wait_bg
leaked=$(grep -l "portaltest-ben" "$WORK"/s* 2>/dev/null | wc -l)
previewed=$(grep -l "portaltest-ben" "$WORK"/p* 2>/dev/null | wc -l)
[ "$leaked" = 0 ] && ok "a parent previewing does not lend the token to anyone else (0 of 100 leaked)" \
  || bad "$leaked of 100 tokenless requests saw Ben while a parent was previewing"
[ "$previewed" = 100 ] && ok "every one of the 100 previews worked" || bad "only $previewed of 100 previews worked"

echo "== 2. a PIN unlocks reading, never earning =="
hdr=$(get 127.0.0.4 /signin -D - -o /dev/null --data "child=$ANA&pin=4826")
cookie=$(grep -i '^set-cookie: gk_kid=' <<<"$hdr" | sed -E 's/^[Ss]et-[Cc]ookie: (gk_kid=[^;]*).*/\1/')
grep -q "location: /me" <<<"$hdr" && [ -n "$cookie" ] && ok "the right PIN signs Ana in on a strange device" \
  || bad "Ana could not sign in with her PIN"
get 127.0.0.4 /me -H "cookie: $cookie" | grep -q "portaltest-ana" && ok "signed in, /me is Ana's record" \
  || bad "/me did not show Ana after signing in"
psql "INSERT INTO tasks(name,minutes,needs_approval) VALUES ('portaltest-job',15,false)" >/dev/null 2>&1
TASK=$(psql "SELECT id FROM tasks WHERE name='portaltest-job'")
before=$(psql "SELECT count(*) FROM earn_claims WHERE child_id=$ANA")
get 127.0.0.4 /claim -H "cookie: $cookie" --data "task=$TASK" | grep -q "Earning only works from your own device" \
  && ok "a job claim from a strange device is refused, PIN or not" || bad "a PIN let Ana claim a job from somebody else's device"
after=$(psql "SELECT count(*) FROM earn_claims WHERE child_id=$ANA")
[ "$before" = "$after" ] && ok "and nothing was written to earn_claims" || bad "earn_claims grew from $before to $after"
# Unless the household turns on pin_may_earn: then a PIN session earns from
# any device. Until 2026-10-20 the setting existed and nothing read it.
pin_earn(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent GW_CONTAINER=genkan-test-no-such-gateway ADGUARD_PASS="" \
              bash "$R/bin/genkan" pin earn "$1" 2>&1; }
o=$(pin_earn on)
[ "$(psql "SELECT pin_may_earn FROM portal_settings")" = t ] && grep -q "can now earn from any device" <<<"$o" \
  && ok "genkan pin earn on switches it on, as kids_agent, and says what it means" || bad "pin earn on: $o"
# A job that waits for a parent, so the claim is recorded and no minutes move
# (section 7 counts Ana's minutes to the last one).
psql "INSERT INTO tasks(name,minutes,needs_approval) VALUES ('portaltest-pin-job',15,true)" >/dev/null 2>&1
TASK2=$(psql "SELECT id FROM tasks WHERE name='portaltest-pin-job'")
get 127.0.0.4 /claim -H "cookie: $cookie" --data "task=$TASK2" -o /dev/null
[ "$(psql "SELECT count(*) FROM earn_claims WHERE child_id=$ANA")" = $((before + 1)) ] \
  && ok "with it on, Ana's PIN session claims a job from somebody else's device" || bad "pin_may_earn on: the claim was still refused"
pin_earn off >/dev/null
sleep 1.6
get 127.0.0.4 /claim -H "cookie: $cookie" --data "task=$TASK2" | grep -q "Earning only works from your own device" \
  && ok "and off again, it is refused at once (no cache to wait out)" || bad "pin_may_earn off: not refused"
[ "$(psql "SELECT count(*) FROM block_events WHERE target_ref='pin-may-earn'")" = 2 ] && ok "both changes are in the audit trail" || bad "pin-may-earn audit rows: $(psql "SELECT count(*) FROM block_events WHERE target_ref='pin-may-earn'")"

# Change the expiry inside the cookie: the signature must stop matching.
IFS=. read -r cid exp mac <<<"${cookie#gk_kid=}"
forged="gk_kid=$cid.$((exp + 86400000)).$mac"
get 127.0.0.4 /me -H "cookie: $forged" | grep -q "Sign in to see your own record" \
  && ok "a cookie with its expiry edited is not a session" || bad "an edited cookie was accepted"

# The names are a choice the Sign in button sends, not buttons of their own: a
# child who typed a PIN and pressed Sign in used to send no name and lose a try.
page=$(get 127.0.0.4 /signin)
grep -q 'type="radio" name="child"' <<<"$page" && ! grep -q '<button[^>]*name="child"' <<<"$page" \
  && ok "the sign-in names are radio choices, sent by the Sign in button" || bad "a sign-in name is still its own submit button"

echo "== 3. the PIN lockout holds under parallel guesses =="
for i in $(seq 1 30); do
  get 127.0.0.5 /signin --data "child=$ANA&pin=$((1000 + i))" -o /dev/null &
done
wait_bg
n=$(psql "SELECT count(*) FROM portal_pin_attempts WHERE ip='127.0.0.5'")
[ "${n:-99}" -le 10 ] && ok "thirty guesses at once were held to $n checked (limit 10)" \
  || bad "thirty guesses at once: $n were checked against the PIN, the limit is 10"
get 127.0.0.5 /signin --data "child=$ANA&pin=4826" | grep -q "Too many wrong PINs" \
  && ok "after that, even the right PIN waits" || bad "the right PIN got through a lockout"
get 127.0.0.6 /signin -D - -o /dev/null --data "child=$ANA&pin=4826" | grep -q "location: /me" \
  && ok "another address is not locked out by the first" || bad "one address's lockout spilled onto another"

echo "== 3b. a child sees their own goals, as the parent does =="
get 127.0.0.1 /me | grep -q "Your goals this week" && bad "goals section shown with no goals set" \
  || ok "no goals, no goals section"
psql "INSERT INTO goals(child_id,metric,direction,target_min,set_by) VALUES
        ($ANA,'video','at_most',360,'test'),($ANA,'earned','at_least',60,'test');
      INSERT INTO category_usage(child_id,day,category,used_min) VALUES ($ANA,CURRENT_DATE,'video',75);" >/dev/null
get 127.0.0.1 /me -o "$WORK/me"
# PORTAL_TEST_SAVE=<dir> keeps this page and the sign-in page, to look at.
if [ -n "${PORTAL_TEST_SAVE:-}" ]; then
  cp "$WORK/me" "$PORTAL_TEST_SAVE/me.html"; get 127.0.0.1 /signin -o "$PORTAL_TEST_SAVE/signin.html"
fi
grep -q "Your goals this week" "$WORK/me" && ok "with goals, /me has a goals section" || bad "/me shows no goals section"
grep -q "Video: no more than 6h a week" "$WORK/me" && grep -q "<b>1h 15m</b>" "$WORK/me" \
  && ok "the video goal reads 'no more than 6h', 1h 15m so far" || bad "the video goal is missing or wrong"
grep -q "Earned by learning: at least 1h a week" "$WORK/me" && ok "the earning goal is there too" \
  || bad "the earning goal is missing"
grep -q "Nothing here ever switches anything off" "$WORK/me" && ok "and it says a goal is not a limit" \
  || bad "the page does not say a goal is not a limit"
# A goal of one child never shows on another's page.
psql "INSERT INTO devices(mac,reserved_ip,child_id,label) SELECT '02:00:00:00:00:a2','127.0.0.9',id,'ben-tablet'
        FROM children WHERE name='portaltest-ben'" >/dev/null
get 127.0.0.9 /me | grep -q "Your goals this week" && bad "Ben's page shows goals that are Ana's" \
  || ok "Ana's goals are not on Ben's page"

echo "== 3c. a child suggests a goal; nothing changes until a parent says yes =="
# docs/KIDS-PORTAL.md: a PIN proves who is asking, not whose device it is. A
# suggestion is a write in a child's name, so it takes the same gate as a job
# claim: the child's own device, or a household that lets a PIN earn.
X='</script><x-genkan-probe>'
sug(){ sleep 1.6; get "$1" /goal-propose -D - -o /dev/null "${@:2}" | tr -d '\r' | sed -nE 's/^location: (.*)/\1/Ip'; }
props(){ psql "SELECT count(*) FROM goal_proposals WHERE child_id=$1 ${2:+AND $2}"; }
get 127.0.0.1 /me | grep -q 'action="/goal-propose"' && ok "Ana's own device offers 'Suggest a goal' on /me" \
  || bad "no suggestion form on Ana's /me"
loc=$(sug 127.0.0.1 --data-urlencode "direction=at_most" --data-urlencode "hours=5" --data-urlencode "metric=video" \
        --data-urlencode "note=less YouTube $X")
[ "$loc" = "/me?goal=sent" ] && [ "$(props $ANA "status='pending' AND via='device' AND metric='video' AND target_min=300")" = 1 ] \
  && ok "a suggestion from her own device is recorded, waiting, as 'device'" || bad "suggestion: $loc, $(props $ANA) rows"
[ "$(psql "SELECT target_min FROM goals WHERE child_id=$ANA AND metric='video'")" = 360 ] \
  && ok "and the goal it would replace is untouched (still 6h)" || bad "a suggestion changed a goal on its own"
get 127.0.0.1 "/me?goal=sent" -o "$WORK/me2"
grep -q "Dad will see it" "$WORK/me2" && grep -q "waiting for Dad" "$WORK/me2" \
  && ok "/me says it was sent and that it is waiting" || bad "/me does not show the waiting suggestion"
if grep -q '<x-genkan-probe' "$WORK/me2"; then bad "the child's own words are markup on /me"
elif grep -q '&lt;x-genkan-probe' "$WORK/me2"; then ok "the child's own words are text on /me"
else bad "the note never showed on /me, so escaping was not tested"; fi
loc=$(sug 127.0.0.1 --data "direction=at_most&hours=4&metric=video")
[ "$loc" = "/me?goal=waiting" ] && [ "$(props $ANA)" = 1 ] \
  && ok "the same goal again while one waits is refused, and nothing is added" || bad "a second video suggestion: $loc, $(props $ANA) rows"
sug 127.0.0.1 --data "direction=at_most&hours=3&metric=gaming" >/dev/null
sug 127.0.0.1 --data "direction=at_least&hours=1&metric=quiz" >/dev/null
loc=$(sug 127.0.0.1 --data "direction=at_most&hours=2&metric=social")
[ "$loc" = "/me?goal=full" ] && [ "$(props $ANA)" = 3 ] \
  && ok "three suggestions a day, and the fourth is refused" || bad "the daily cap: $loc, $(props $ANA) rows"
get 127.0.0.1 /me | grep -q "That is three suggestions today" && ok "and /me stops offering the form" \
  || bad "/me still offers the form at the cap"
sleep 1.6
get 127.0.0.4 /goal-propose -H "cookie: $cookie" --data "direction=at_most&hours=1&metric=online" \
  | grep -q "Suggesting a goal only works from your own device" && [ "$(props $ANA "metric='online'")" = 0 ] \
  && ok "a PIN session on somebody else's device cannot suggest" || bad "a PIN let a suggestion in from a strange device"
loc=$(sug 127.0.0.9 --data "direction=at_most&hours=2&metric=astrology")
loc2=$(sug 127.0.0.9 --data "direction=at_most&hours=99999&metric=video")
[ "$loc" = "/me?goal=bad" ] && [ "$loc2" = "/me?goal=bad" ] && [ "$(props "(SELECT id FROM children WHERE name='portaltest-ben')")" = 0 ] \
  && ok "an unknown goal or an impossible number of hours is refused" || bad "bad input: $loc / $loc2"

# A household that lets a PIN earn lets a PIN suggest too, and the parent is
# told it came by PIN. Ben signs in on a device that is not his.
BEN=$(psql "SELECT id FROM children WHERE name='portaltest-ben'")
psql "UPDATE children SET portal_pin='$SALT:$(printf '%s:%s' "$SALT" 5937 | sha256sum | cut -d' ' -f1)' WHERE id=$BEN" >/dev/null
bcookie=$(get 127.0.0.10 /signin -D - -o /dev/null --data "child=$BEN&pin=5937" \
  | grep -i '^set-cookie: gk_kid=' | sed -E 's/^[Ss]et-[Cc]ookie: (gk_kid=[^;]*).*/\1/')
pin_earn on >/dev/null 2>&1
loc=$(sug 127.0.0.10 -H "cookie: $bcookie" --data "direction=at_least&hours=2&metric=earned")
pin_earn off >/dev/null 2>&1
[ "$loc" = "/me?goal=sent" ] && [ "$(props $BEN "via='pin'")" = 1 ] \
  && ok "with pin_may_earn on, a PIN session may suggest, and it is recorded as 'pin'" || bad "PIN suggestion with pin_may_earn: $loc"

# The parent's side: a throwaway dashboard on loopback, as a kids_app login,
# with docker and the CLI switched off, so nothing it does reaches a gateway.
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $DROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
DPORT=$(python3 -I -c '
import random, socket
for _ in range(200):
    p = random.randrange(20000, 32000); s = socket.socket()
    try: s.bind(("127.0.0.1", p)); print(p); break
    except OSError: pass
    finally: s.close()')
DTOK="dash-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
mkdir -p "$WORK/nodocker"; printf '#!/bin/sh\nexit 1\n' > "$WORK/nodocker/docker"; chmod +x "$WORK/nodocker/docker"
PATH="$WORK/nodocker:$PATH" KIDS_DB_URL="postgres://$DROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DB="$DB" BIND=127.0.0.1 PORT=$DPORT \
  KIDNET=/bin/false DASH_TOKEN="$DTOK" GW_CONTAINER=genkan-portaltest-no-gateway GENKAN_ROOT="$WORK" \
  SPEEDTEST_HOST=127.0.0.1 SPEEDTEST_PORT=9 QUIZ_DIR="$WORK/quizzes" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 &
DASH_PID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$DPORT/" && break; sleep 0.2; done
dpost(){ curl -s -H "x-dash-token: $DTOK" -H 'content-type: application/json' --data "$2" "http://127.0.0.1:$DPORT$1"; }
curl -s "http://127.0.0.1:$DPORT/" -o "$WORK/home"
grep -q "suggests a goal" "$WORK/home" && grep -q "replaces no more than 6h a week" "$WORK/home" \
  && grep -q ">by PIN<" "$WORK/home" \
  && ok "the parent's Home lists the suggestions, says which goal one would replace, and which came by PIN" \
  || bad "Home does not list the suggestions: $(tail -2 "$WORK/dash.log")"
if grep -q '<x-genkan-probe' "$WORK/home"; then bad "the child's words are markup on the parent's Home"
elif grep -q '&lt;x-genkan-probe' "$WORK/home"; then ok "and the child's words are text there too"
else bad "the note never showed on Home, so escaping was not tested"; fi
VID=$(psql "SELECT id FROM goal_proposals WHERE child_id=$ANA AND metric='video'")
GAM=$(psql "SELECT id FROM goal_proposals WHERE child_id=$ANA AND metric='gaming'")
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'content-type: application/json' --data "{\"id\":$VID,\"decision\":\"approve\"}" \
         "http://127.0.0.1:$DPORT/api/goal-proposal")
[ "$code" = 403 ] && [ "$(props $ANA "status='pending'")" = 3 ] && ok "without the dashboard's token, nothing is decided" \
  || bad "an approval without the token: HTTP $code"
o=$(dpost /api/goal-proposal "{\"id\":$VID,\"decision\":\"approve\"}")
[ "$(psql "SELECT target_min||' '||set_by FROM goals WHERE child_id=$ANA AND metric='video'")" = "300 dashboard (suggested on /me)" ] \
  && [ "$(psql "SELECT status FROM goal_proposals gp JOIN goals g ON g.id=gp.goal_id WHERE gp.id=$VID")" = approved ] \
  && ok "'Set it' makes it the goal (5h) and records the answer beside it" || bad "approve: $o"
o=$(dpost /api/goal-proposal "{\"id\":$VID,\"decision\":\"decline\"}")
grep -q "already answered" <<<"$o" && [ "$(psql "SELECT status FROM goal_proposals WHERE id=$VID")" = approved ] \
  && ok "a second answer finds nothing waiting and changes nothing" || bad "second answer: $o"
o=$(dpost /api/goal-proposal "{\"id\":$GAM,\"decision\":\"decline\"}")
[ "$(psql "SELECT status FROM goal_proposals WHERE id=$GAM")" = declined ] && [ "$(psql "SELECT count(*) FROM goals WHERE child_id=$ANA AND metric='gaming'")" = 0 ] \
  && ok "'Not this time' records the answer and sets no goal" || bad "decline: $o"
get 127.0.0.1 /me -o "$WORK/me3"
grep -q "Dad said yes" "$WORK/me3" && grep -q "not this time" "$WORK/me3" && grep -q "Video: no more than 5h a week" "$WORK/me3" \
  && ok "Ana's /me shows both answers, and the new goal" || bad "/me after the answers"
kill "$DASH_PID" 2>/dev/null; wait "$DASH_PID" 2>/dev/null; DASH_PID=""

echo "== 4. open quiz rounds are capped per child =="
# Every quiz page holds a round in memory for 45 minutes. Twenty one pages: the
# first round must be gone, the newest must still grade.
tok(){ get 127.0.0.1 /quiz/astronomy | sed -nE 's/.*name=t value="([0-9a-f]{32})".*/\1/p'; }
first=$(tok)
for _ in $(seq 1 19); do tok >/dev/null; done
last=$(tok)
if [ -z "$first" ] || [ -z "$last" ]; then bad "could not open a quiz round"
else
  get 127.0.0.1 /quiz/submit --data "t=$first" | grep -q "That round expired" \
    && ok "the twenty first round expires the first" || bad "twenty one rounds open for one child, the first still graded"
  sleep 1.6   # the portal's brake on POSTs from one child
  get 127.0.0.1 /quiz/submit --data "t=$last" | grep -q 'class="score"' \
    && ok "the newest round still grades" || bad "the newest round did not grade"
fi

echo "== 5. an oversized body is refused and the portal carries on =="
head -c 50000 /dev/zero | tr '\0' a > "$WORK/big"
code=$(get 127.0.0.7 /signin --data-binary @"$WORK/big" -o /dev/null -w '%{http_code}' --max-time 5)
case "$code" in 200|302) bad "a 50 kB sign-in body was read and answered ($code)";;
  *) ok "a 50 kB sign-in body is cut off (curl saw $code)";; esac
get 127.0.0.1 / | grep -q "portaltest-ana" && ok "and the portal still answers" || bad "the portal stopped answering"

echo "== 6. a stranger's bank is text, never markup =="
raw=(); shown=()
for p in / /hub /learn "/learn?year=5" /study/xss-probe /quiz/xss-probe; do
  get 127.0.0.1 "$p" -o "$WORK/page"
  grep -q '<x-genkan-probe' "$WORK/page" && raw+=("$p")
  grep -q '&lt;x-genkan-probe' "$WORK/page" && shown+=("$p")
done
[ "${#raw[@]}" = 0 ] && ok "no page carries the bank's markup raw" || bad "raw markup from a bank on: ${raw[*]}"
for p in /study/xss-probe /quiz/xss-probe; do
  [[ " ${shown[*]} " == *" $p "* ]] && ok "$p really showed the hostile bank, escaped" \
    || bad "$p never showed the hostile bank, so it was not tested"
done
# The result page quotes the questions back with the answer and why.
t=$(get 127.0.0.1 /quiz/xss-probe | sed -nE 's/.*name=t value="([0-9a-f]{32})".*/\1/p')
sleep 1.6
get 127.0.0.1 /quiz/submit --data "t=$t&q0=0&q1=0&q2=0" -o "$WORK/page"
if grep -q '<x-genkan-probe' "$WORK/page"; then bad "the result page carries the bank's markup raw"
elif grep -q '&lt;x-genkan-probe' "$WORK/page"; then ok "the result page explains the misses, escaped"
else bad "the result page never showed the hostile bank, so it was not tested"; fi

echo "== 7. a quiz pays what it says, once, and never past the cap =="
# Minutes are the household's money. A pass pays the bank's minutes, the same
# round never pays twice, a bank pays once per cooldown, and the day's quiz
# minutes stop at the cap. The perfect-round bonus counts towards the cap, as
# the Learn to earn screen promises: until 2026-10-15 it was added after the
# cap, so the day could end past it. The portal answers a second POST from one
# child within 1.5 seconds with "slow down", hence the pauses below; grading is
# also queued per child, so even a slow grade cannot pay twice.
quiz_earned(){ psql "SELECT COALESCE(sum(minutes),0) FROM time_events WHERE child_id=$ANA AND kind='earn' AND reason LIKE 'quiz:%'"; }
# answers <page> -> "t=<token>&q0=<right>&q1=<right>..." from a round page whose
# right answer is the choice that says RIGHT (see the earn-probe banks).
answers(){ python3 - "$1" <<'PY'
import re, sys
h = open(sys.argv[1], encoding="utf-8").read()
t = re.search(r'name=t value="([0-9a-f]{32})"', h)
if not t: sys.exit(0)
picks = re.findall(r'name="q(\d+)" value="(\d+)" required>RIGHT<', h)
print("t=" + t.group(1) + "".join(f"&q{q}={v}" for q, v in picks))
PY
}
CAP=$(psql "SELECT quiz_daily_cap_min FROM earn_settings_effective WHERE child_id=$ANA")
BONUS=$(psql "SELECT mastery_bonus_min FROM earn_settings_effective WHERE child_id=$ANA")
PER=7   # every earn-probe bank pays 7, so the cap is crossed part way through a pass
base=$(quiz_earned)
pause(){ sleep 1.6; }

pause; get 127.0.0.1 /quiz/earn-probe-1 -o "$WORK/r1"
f=$(answers "$WORK/r1")
get 127.0.0.1 /quiz/submit --data "$f" -o "$WORK/g1"
got=$(( $(quiz_earned) - base ))
[ "$got" = $((PER + BONUS)) ] && ok "a perfect round pays the bank's $PER minutes plus the $BONUS bonus" \
  || bad "a perfect round paid $got, expected $((PER + BONUS)) ($(grep -o '<b>[^<]*</b>' "$WORK/g1" | head -2 | tr '\n' ' '))"
grep -q "+$((PER + BONUS)) minutes" "$WORK/g1" && ok "and the page says the same number" || bad "the result page does not say +$((PER + BONUS))"
led=$(psql "SELECT bonus_min FROM time_ledger WHERE child_id=$ANA AND day=CURRENT_DATE")
[ "$led" = "$(quiz_earned)" ] && ok "the minutes are on today's clock, not only in the history" || bad "ledger bonus $led, history $(quiz_earned)"

before=$(quiz_earned)
pause; get 127.0.0.1 /quiz/submit --data "$f" | grep -q "That round expired" && ok "the same round sent again is refused" || bad "a round graded twice"
[ "$(quiz_earned)" = "$before" ] && ok "and pays nothing" || bad "a replayed round paid $(( $(quiz_earned) - before ))"

# A failed round pays nothing.
get 127.0.0.1 /quiz/earn-probe-2 -o "$WORK/r2"
t=$(sed -nE 's/.*name=t value="([0-9a-f]{32})".*/\1/p' "$WORK/r2")
before=$(quiz_earned)
pause; get 127.0.0.1 /quiz/submit --data "t=$t" | grep -q "No minutes" && ok "a failed round says no minutes" || bad "a failed round did not say no minutes"
[ "$(quiz_earned)" = "$before" ] && ok "and pays none" || bad "a failed round paid"

# The same bank twice, in two tabs, submitted together: one pays, and the
# other is refused (by the brake now, by the cooldown if it ever got through).
get 127.0.0.1 /quiz/earn-probe-3 -o "$WORK/r3a"; get 127.0.0.1 /quiz/earn-probe-3 -o "$WORK/r3b"
fa=$(answers "$WORK/r3a"); fb=$(answers "$WORK/r3b")
before=$(quiz_earned)
pause; get 127.0.0.1 /quiz/submit --data "$fa" -o /dev/null & get 127.0.0.1 /quiz/submit --data "$fb" -o /dev/null & wait_bg
paid=$(psql "SELECT count(*) FROM time_events WHERE child_id=$ANA AND reason='quiz:earn-probe-3'")
[ "$paid" = 1 ] && ok "one bank in two tabs at once pays once" || bad "one bank in two tabs paid $paid times ($(( $(quiz_earned) - before )) min)"

# Two more perfect rounds, one at a time. At 7 a pass and a 5 bonus the day
# stands at 24 of 30: the next pays 6 and no bonus, and the one after nothing.
pause; get 127.0.0.1 /quiz/earn-probe-4 -o "$WORK/r4"; pause
get 127.0.0.1 /quiz/submit --data "$(answers "$WORK/r4")" -o "$WORK/g4"
total=$(quiz_earned)
[ "$total" -le "$CAP" ] && ok "a perfect round near the cap stops at the cap: $total of $CAP"   || bad "a perfect round near the cap paid past it: $total minutes from quizzes today, cap $CAP"
[ "$total" = "$CAP" ] && ok "and reaches it exactly, not short of it" || bad "quizzes stopped at $total, cap $CAP"
pause; get 127.0.0.1 /quiz/earn-probe-5 -o "$WORK/r5"; pause
get 127.0.0.1 /quiz/submit --data "$(answers "$WORK/r5")" -o "$WORK/g5"
[ "$(quiz_earned)" = "$total" ] && grep -q "today's $CAP minute quiz cap" "$WORK/g5"   && ok "the next pass pays nothing and says it is today's cap" || bad "past the cap: $(quiz_earned) earned, page: $(grep -o '<b>[^<]*</b>[^<]*' "$WORK/g5" | head -1)"

echo "== 8. a job pays once a day, and only the jobs on your own list =="
# A trusted job (no parent's OK needed) lands on the clock the moment it is
# tapped. "One go at each a day" is what stops it paying fifty times, so it
# must hold when the button is tapped ten times at once (the 1.5 second POST
# brake turns most of those away; claiming is queued per child as well) and
# when it is tapped again later.
psql "INSERT INTO tasks(name,minutes,needs_approval,active,everyone,set_by) VALUES
        ('portaltest-shower',5,false,true,true,'test'),
        ('portaltest-dishes',30,true,true,true,'test'),
        ('portaltest-bens-job',20,false,true,false,'test');
      INSERT INTO task_offers(task_id,child_id,active,set_by)
        SELECT t.id,c.id,true,'test' FROM tasks t, children c
         WHERE t.name='portaltest-bens-job' AND c.name='portaltest-ben';" >/dev/null
tid(){ psql "SELECT id FROM tasks WHERE name='$1'"; }
job_paid(){ psql "SELECT COALESCE(sum(minutes),0) FROM time_events WHERE child_id=$ANA AND reason='task:$1'"; }
claims(){ psql "SELECT count(*) FROM earn_claims WHERE child_id=$ANA AND task_id=$(tid "$1")"; }

SHOWER=$(tid portaltest-shower)
sleep 1.6
for i in $(seq 1 10); do get 127.0.0.1 /claim --data "task=$SHOWER" -o /dev/null & done; wait_bg
[ "$(claims portaltest-shower)" = 1 ] && ok "ten taps at once on a trusted job make one claim" \
  || bad "ten taps at once made $(claims portaltest-shower) claims"
[ "$(job_paid portaltest-shower)" = 5 ] && ok "and pay its 5 minutes once" || bad "a trusted job paid $(job_paid portaltest-shower) minutes"
sleep 1.6; get 127.0.0.1 /claim --data "task=$SHOWER" -o /dev/null
[ "$(claims portaltest-shower)" = 1 ] && [ "$(job_paid portaltest-shower)" = 5 ] && ok "tapping it again later today pays nothing" || bad "a second go paid"

sleep 1.6; get 127.0.0.1 /claim --data "task=$(tid portaltest-dishes)" -o /dev/null
st=$(psql "SELECT status FROM earn_claims WHERE child_id=$ANA AND task_id=$(tid portaltest-dishes)")
[ "$st" = pending ] && ok "a job that needs a parent's OK waits for one" || bad "a job needing approval is '$st'"
[ "$(job_paid portaltest-dishes)" = 0 ] && ok "and pays nothing yet" || bad "a job needing approval paid before anyone said yes"

sleep 1.6; get 127.0.0.1 /claim --data "task=$(tid portaltest-bens-job)" -o /dev/null
[ "$(claims portaltest-bens-job)" = 0 ] && ok "a job on a sibling's list cannot be claimed" || bad "Ana claimed Ben's job"
get 127.0.0.2 "/claim?kid=portaltest-ana" --data "task=$SHOWER" -o /dev/null
[ "$(job_paid portaltest-shower)" = 5 ] && ok "a device that is not Ana's cannot claim as Ana" || bad "another device claimed as Ana"

echo "== 9. claiming a device grants nothing until a parent says yes =="
# Off by default. With it on, a device Genkan does not know can say whose it
# is. Without the child's claim PIN the claim waits for a parent, and until
# then it must grant nothing at all (portal.mjs, doClaim): not the child's
# page, not their history, not a job paid to them. With the PIN it takes
# effect at once, so the PIN must not be guessable by trying them all.
psql "INSERT INTO devices(mac,reserved_ip,label) VALUES ('02:00:00:00:00:c4','127.0.0.4','new-phone'),('02:00:00:00:00:c5','127.0.0.5','another-phone'),('02:00:00:00:00:c6','127.0.0.6','third-phone');" >/dev/null
CSALT=c0ffee99
psql "UPDATE children SET claim_pin='$CSALT:$(printf '%s:%s' "$CSALT" 7391 | sha256sum | cut -d' ' -f1)' WHERE name='portaltest-ben'" >/dev/null
BEN=$(psql "SELECT id FROM children WHERE name='portaltest-ben'")
get 127.0.0.4 / | grep -q "isn't recognised" && ok "with claiming off, an unknown device is told to ask, and offered nothing" \
  || bad "claiming off: an unknown device was offered something"
psql "UPDATE claim_settings SET mode='enforce'" >/dev/null
get 127.0.0.4 / | grep -q 'action="/claim-device"' && ok "with claiming on, it is asked whose it is" || bad "claiming on: no claim form"

get 127.0.0.4 /claim-device --data "child=$ANA" -o "$WORK/c1"
[ "$(psql "SELECT child_id||'/'||claim_pending FROM devices WHERE reserved_ip='127.0.0.4'")" = "$ANA/true" ] \
  && ok "a claim without a PIN binds the device, pending a parent" || bad "claim without PIN: $(psql "SELECT child_id, claim_pending FROM devices WHERE reserved_ip='127.0.0.4'")"
body=$(get 127.0.0.4 /)
if grep -q "Hi portaltest-ana" <<<"$body" || ! grep -qi "waiting for a grown-up" <<<"$body"; then
  bad "a pending claim already shows Ana's page, or does not say it is waiting: $(grep -o '<h1>[^<]*</h1>\|<div class="msg">[^<]*\|Hi portaltest-ana[^<]*' <<<"$body" | head -3 | tr '\n' ' ')"
else ok "while it is pending, the device is told it is waiting for a grown-up, not shown Ana's page"; fi
get 127.0.0.4 /me | grep -q "Your goals this week\|minutes left" && bad "a pending claim reads Ana's own page" || ok "nor her /me"
# A job Ana has not done today, so only the pending claim can stop it.
psql "INSERT INTO tasks(name,minutes,needs_approval,active,everyone,set_by) VALUES ('portaltest-feed-cat',10,false,true,true,'test')" >/dev/null
before=$(psql "SELECT count(*) FROM earn_claims WHERE child_id=$ANA")
sleep 1.6; get 127.0.0.4 /claim --data "task=$(psql "SELECT id FROM tasks WHERE name='portaltest-feed-cat'")" -o /dev/null
[ "$(psql "SELECT count(*) FROM earn_claims WHERE child_id=$ANA")" = "$before" ] && ok "nor claim a job in her name" || bad "a pending device claimed a job as Ana"
psql "UPDATE devices SET claim_pending=false WHERE reserved_ip='127.0.0.4'" >/dev/null
body=$(get 127.0.0.4 /)
grep -q "portaltest-ana" <<<"$body" && ! grep -q 'action="/claim-device"' <<<"$body"   && ok "once a parent confirms, it is Ana's device" || bad "a confirmed claim does not show Ana"

# Ben has a claim PIN. Guessing it: ten wrong tries from one address, then the
# right one must still be refused for a while.
for p in 0000 1111 2222 3333 4444 5555 6666 8888 9999 1234; do
  get 127.0.0.5 /claim-device --data "child=$BEN&pin=$p" -o /dev/null
done
[ "$(psql "SELECT count(*) FROM device_claims WHERE ip='127.0.0.5' AND outcome='wrong-pin'")" = 10 ] \
  && ok "ten wrong PINs are each recorded for a parent to see" || bad "wrong PINs recorded: $(psql "SELECT count(*) FROM device_claims WHERE ip='127.0.0.5'")"
get 127.0.0.5 /claim-device --data "child=$BEN&pin=7391" -o "$WORK/c2"
[ "$(psql "SELECT COALESCE(child_id::text,'none') FROM devices WHERE reserved_ip='127.0.0.5'")" = none ] \
  && ok "after ten wrong PINs the right one is refused too, so the PIN cannot be found by trying them all" \
  || bad "the claim PIN was found by guessing: the device is now Ben's"
grep -q -i "too many\|wait" "$WORK/c2" && ok "and the page says to wait" || bad "the page after ten wrong PINs: $(grep -o '<div class="msg">[^<]*' "$WORK/c2")"
for i in $(seq 1 30); do get 127.0.0.6 /claim-device --data "child=$BEN&pin=$(printf '%04d' "$i")" -o /dev/null & done; wait_bg
n=$(psql "SELECT count(*) FROM device_claims WHERE ip='127.0.0.6' AND outcome='wrong-pin'")
[ "$n" -le 10 ] && ok "thirty guesses at once from another address get at most ten tries ($n)" || bad "thirty guesses at once got $n tries"
psql "UPDATE claim_settings SET mode='off'" >/dev/null

echo "== 10. the portal's role can read every view the portal reads =="
# A view runs with its owner's rights, but a SQL function inside one runs with
# the caller's. schedule_next and blocked_device_ips call such functions, and
# the portal catches their errors and says nothing, so a missing grant behind
# them passes every page check above. Asked directly here instead.
asrole(){ docker exec -i -e PGPASSWORD="$PW" "$PG" psql -h 127.0.0.1 -U "$ROLE" -d "$DB" -tAc "$1" 2>&1 </dev/null; }
broken=()
for v in time_remaining child_day_usage schedule_next blocked_device_ips slow_lane_children \
         earn_settings_effective task_offer_effective quiz_bank_summary; do
  out=$(asrole "SELECT count(*) FROM (SELECT * FROM $v LIMIT 5) x")
  [[ "$out" =~ ^[0-9]+$ ]] || broken+=("$v: ${out:0:80}")
done
[ "${#broken[@]}" = 0 ] && ok "all eight views answer the portal's role, functions inside them included" \
  || bad "the portal's role cannot read: ${broken[*]}"

echo
echo "portal: $pass passed, $fail failed"
[ "$fail" = 0 ]
