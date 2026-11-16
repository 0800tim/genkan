#!/usr/bin/env bash
# genkan:summary=Proves the parent's earning controls pay what they say, once, and refuse nonsense.
#
# Minutes are the household's money, and the Learn to earn screen is where a
# parent sets their price: jobs and what each pays a child, quiz prices, the
# daily cap and the perfect-round bonus, and the button that approves a job a
# child says they have done. This suite drives those controls through the real
# dashboard and reads what landed in the database:
#
#   1. approving a job pays THAT child's price for it, onto today's clock
#   2. a claim is decided once: approving it twice, or ten times at once, pays once
#   3. declining pays nothing, and a job someone has claimed is never deleted
#   4. every price and setting refuses a number outside its range, and saves nothing
#
# IT NEVER TOUCHES THE HOUSEHOLD. Its own database, and the dashboard runs with
# GENKAN_DEMO=1, so the one shell-out on this path (reopening a child who was
# out of time) is stopped before anything runs.
#
#   sudo not required. Needs docker, node, curl and a running postgres container
#   publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_earn_test_$$"
ROLE="genkan_earn_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
PORT=$(( 24000 + $$ % 9000 ))
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
DASH_PID=""
cleanup(){
  # By PID only: this box runs other people's node servers.
  [ -n "$DASH_PID" ] && { kill "$DASH_PID" 2>/dev/null; wait "$DASH_PID" 2>/dev/null; }
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }

echo "== a throwaway database, a throwaway dashboard =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $ROLE"; exit 1; }
psql "INSERT INTO children(name,age,kind) VALUES ('earntest-ana',10,'child'),('earntest-ben',8,'child');" >/dev/null
ANA=$(psql "SELECT id FROM children WHERE name='earntest-ana'")
BEN=$(psql "SELECT id FROM children WHERE name='earntest-ben'")
[ -n "$ANA" ] && [ -n "$BEN" ] && ok "two invented children" || { bad "could not seed the family"; exit 1; }

KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DEMO=1 GENKAN_DB="$DB" \
  BIND=127.0.0.1 PORT=$PORT DASH_TOKEN="" KIDNET=/bin/false \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 &
DASH_PID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$PORT/" && break; sleep 0.2; done
curl -s -o /dev/null "http://127.0.0.1:$PORT/" && ok "dashboard answering on :$PORT (demo mode)" \
  || { bad "dashboard did not start"; tail -5 "$WORK/dash.log"; exit 1; }

# api <path> <json> -> "<http code> <body>"
api(){ curl -s -w '\n%{http_code}' -X POST -H 'content-type: application/json' --data "$2" "http://127.0.0.1:$PORT$1" \
         | python3 -c 'import sys; b=sys.stdin.read().rsplit("\n",1); print(b[-1], b[0])'; }
code(){ api "$1" "$2" | cut -d' ' -f1; }
paid(){ psql "SELECT COALESCE(sum(minutes),0) FROM time_events WHERE child_id=$1 AND kind='earn' AND reason LIKE 'task:%'"; }
ledger(){ psql "SELECT COALESCE(bonus_min,0) FROM time_ledger WHERE child_id=$1 AND day=CURRENT_DATE"; }
claim(){ psql "INSERT INTO earn_claims(child_id,task_id,status) VALUES($1,$2,'pending') RETURNING id" | head -1; }

echo "== 1. a job pays that child's price for it =="
r=$(api /api/task '{"action":"create","name":"Hang the washing","minutes":20,"needs_approval":true}')
[ "${r%% *}" = 200 ] && ok "a job worth 20 minutes is created" || bad "creating a job: $r"
JOB=$(psql "SELECT id FROM tasks WHERE name='Hang the washing'")
r=$(api /api/task "{\"action\":\"reward\",\"id\":$JOB,\"child_id\":$BEN,\"minutes\":35}")
[ "${r%% *}" = 200 ] && ok "Ben's price for it is set to 35" || bad "setting Ben's price: $r"
c=$(claim "$BEN" "$JOB")
r=$(api /api/claim "{\"id\":$c,\"decision\":\"approve\"}")
[ "$(paid "$BEN")" = 35 ] && ok "approving Ben's claim pays Ben's 35, not the usual 20" || bad "Ben was paid $(paid "$BEN") ($r)"
[ "$(ledger "$BEN")" = 35 ] && ok "and it is on today's clock" || bad "Ben's ledger bonus is $(ledger "$BEN")"
grep -q '"ok":true' <<<"$r" && grep -q "35" <<<"$r" && ok "and the reply says so" || bad "the reply: $r"

echo "== 2. a claim is decided once =="
r=$(api /api/claim "{\"id\":$c,\"decision\":\"approve\"}")
grep -q "already decided" <<<"$r" && ok "approving it again says it is already decided" || bad "a second approval: $r"
[ "$(paid "$BEN")" = 35 ] && ok "and pays nothing more" || bad "a second approval paid; Ben has $(paid "$BEN")"
c=$(claim "$ANA" "$JOB")
# Wait for these ten only: a bare `wait` would wait for the dashboard too.
reqs=()
for i in $(seq 1 10); do api /api/claim "{\"id\":$c,\"decision\":\"approve\"}" >/dev/null & reqs+=($!); done
wait "${reqs[@]}"
[ "$(paid "$ANA")" = 20 ] && ok "ten approvals at once pay Ana's 20 once" || bad "ten approvals at once paid Ana $(paid "$ANA")"
[ "$(psql "SELECT count(*) FROM time_events WHERE child_id=$ANA AND kind='earn'")" = 1 ] \
  && ok "and leave one line in her history" || bad "ten approvals left $(psql "SELECT count(*) FROM time_events WHERE child_id=$ANA AND kind='earn'") lines"

echo "== 3. declining pays nothing; a claimed job is never deleted =="
c=$(claim "$ANA" "$JOB")
before=$(paid "$ANA")
r=$(api /api/claim "{\"id\":$c,\"decision\":\"decline\"}")
[ "$(paid "$ANA")" = "$before" ] && ok "a declined claim pays nothing" || bad "a declined claim paid"
[ "$(psql "SELECT status FROM earn_claims WHERE id=$c")" = declined ] && ok "and is recorded as declined" || bad "status after decline: $(psql "SELECT status FROM earn_claims WHERE id=$c")"
[ "$(code /api/claim '{"id":"1; DROP TABLE tasks","decision":"approve"}')" = 400 ] && ok "a claim id that is not a number is refused" || bad "a non-numeric claim id was accepted"
[ "$(code /api/claim '{"id":1,"decision":"maybe"}')" = 400 ] && ok "a decision that is not approve or decline is refused" || bad "an odd decision was accepted"
r=$(api /api/task "{\"action\":\"delete\",\"id\":$JOB}")
[ "$(psql "SELECT active FROM tasks WHERE id=$JOB")" = f ] && ok "deleting a job that was claimed switches it off instead" || bad "deleting a claimed job: $r / $(psql "SELECT count(*) FROM tasks WHERE id=$JOB") rows"
[ "$(paid "$BEN")" = 35 ] && ok "and what Ben earned for it is still in his history" || bad "Ben's history changed"
api /api/task '{"action":"create","name":"Never claimed","minutes":5}' >/dev/null
NEVER=$(psql "SELECT id FROM tasks WHERE name='Never claimed'")
api /api/task "{\"action\":\"delete\",\"id\":$NEVER}" >/dev/null
[ "$(psql "SELECT count(*) FROM tasks WHERE id=$NEVER")" = 0 ] && ok "a job nobody claimed is really removed" || bad "an unclaimed job was not removed"
# A job removed after it was claimed: approving the old claim must not pay a
# price looked up from somewhere else.
api /api/task '{"action":"create","name":"Short lived","minutes":15}' >/dev/null
SHORT=$(psql "SELECT id FROM tasks WHERE name='Short lived'")
c=$(claim "$BEN" "$SHORT")
psql "UPDATE tasks SET active=false WHERE id=$SHORT" >/dev/null
before=$(paid "$BEN")
r=$(api /api/claim "{\"id\":$c,\"decision\":\"approve\"}")
[ "$(paid "$BEN")" = $((before + 15)) ] && ok "a job switched off after Ben did it still pays its 15 when approved" \
  || bad "approving a claim on a switched-off job: $r"

echo "== 4. prices and settings refuse what they cannot mean =="
n=$(psql "SELECT count(*) FROM tasks")
for m in 0 -5 481 '"ten"' 1e9; do
  [ "$(code /api/task "{\"action\":\"create\",\"name\":\"Bad price\",\"minutes\":$m}")" = 400 ] || bad "a job worth $m minutes was accepted"
done
[ "$(psql "SELECT count(*) FROM tasks")" = "$n" ] && ok "a job worth 0, -5, 481, \"ten\" or 1e9 minutes is refused, and nothing is saved" || bad "a refused job was saved anyway"
[ "$(code /api/task '{"action":"create","name":"","minutes":10}')" = 400 ] && ok "a job with no name is refused" || bad "a nameless job was accepted"
r=$(api /api/task '{"action":"create","name":"<script>alert(1)</script>Mow","minutes":10}')
# Stored as typed, shown as text: escaping happens where a page is built.
curl -s "http://127.0.0.1:$PORT/earn" -o "$WORK/earn.html"
if grep -q '<script>alert(1)</script>Mow' "$WORK/earn.html"; then bad "the Learn to earn page carries a job name's markup raw"
elif grep -q '&lt;script&gt;alert(1)&lt;/script&gt;Mow' "$WORK/earn.html"; then ok "markup in a job name is shown as text on the Learn to earn page"
else bad "the job with markup in its name never appeared on /earn, so it was not tested"; fi
[ "$(code /api/task "{\"action\":\"reward\",\"id\":$JOB,\"child_id\":$BEN,\"minutes\":9999}")" = 400 ] \
  && ok "a child's price of 9999 is refused" || bad "a child's price of 9999 was accepted"

BANK=$(ls "$R"/portal/quizzes/*.json | head -1 | xargs -n1 basename | sed 's/\.json$//')
[ "$(code /api/quiz "{\"bank_id\":\"$BANK\",\"child_id\":$ANA,\"minutes\":121}")" = 400 ] && ok "a quiz pass worth 121 minutes is refused" || bad "a 121 minute quiz price was accepted"
[ "$(code /api/quiz "{\"bank_id\":\"../../etc/passwd\",\"child_id\":$ANA,\"minutes\":5}")" = 400 ] && ok "a bank id that is a path is refused" || bad "a path-shaped bank id was accepted"
r=$(api /api/quiz "{\"bank_id\":\"$BANK\",\"child_id\":$ANA,\"minutes\":12}")
[ "$(psql "SELECT minutes FROM quiz_settings WHERE child_id=$ANA AND bank_id='$BANK'")" = 12 ] \
  && ok "a quiz price of 12 for Ana is saved" || bad "a quiz price did not save: $r"

for body in '{"quiz_daily_cap_min":601}' '{"quiz_daily_cap_min":-1}' '{"mastery_bonus_min":61}' \
            '{"quiz_cooldown_min":1441}' '{"default_minutes_per_pass":0}'; do
  [ "$(code /api/earnsettings "$body")" = 400 ] || bad "earning settings $body were accepted"
done
[ "$(psql "SELECT count(*) FROM earn_settings WHERE set_by='dashboard'")" = 0 ] \
  && ok "a cap of 601 or -1, a bonus of 61, a rest of 1441, a pass worth 0: all refused, nothing saved" \
  || bad "a refused setting was saved"
r=$(api /api/earnsettings "{\"child_id\":$BEN,\"quiz_daily_cap_min\":45}")
[ "$(psql "SELECT quiz_daily_cap_min FROM earn_settings_effective WHERE child_id=$BEN")" = 45 ] \
  && ok "Ben's own cap of 45 takes effect for Ben" || bad "Ben's cap: $r"
house=$(psql "SELECT quiz_daily_cap_min FROM earn_settings_effective WHERE child_id=$ANA")
[ "$house" != 45 ] && ok "and not for Ana ($house)" || bad "Ben's cap leaked to Ana"
r=$(api /api/earnsettings "{\"child_id\":$BEN}")
[ "$(psql "SELECT count(*) FROM earn_settings WHERE child_id=$BEN")" = 0 ] && ok "clearing every box puts Ben back on the house rules" || bad "Ben's override was not cleared: $r"
[ "$(code /api/earnsettings '{"child_id":999999,"quiz_daily_cap_min":10}')" = 400 ] && ok "settings for a child who does not exist are refused" || bad "settings for a missing child were accepted"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
