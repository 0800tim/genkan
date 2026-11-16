#!/usr/bin/env bash
# genkan:summary=The Notifications page's own controls: what they store, what they refuse, and that a route's secret never reaches the page.
#
# A parent adds, edits, switches off and removes notification routes on the
# dashboard (dashboard/notify.mjs, notifyApi) as well as with bin/genkan-notify.
# test/notify-test.sh proves the sending; nothing ran the page's half until
# 2026-10-21. This proves:
#
#   1. every control is behind the dashboard's token
#   2. a route added on the page is stored exactly as asked
#   3. everything the page refuses changes nothing
#   4. the page and genkan-notify agree on which addresses a route may have
#      (notify.mjs says "the two surfaces must not disagree"; this holds them to it)
#   5. editing keeps the address and the token unless new ones are given
#   6. off, on and remove do what they say, and only to the route named
#   7. the page never shows a route's address beyond scheme and host, and
#      never its token. Until 2026-10-21 a webhook's user:password@ and an
#      ntfy topic passed as ?topic= were both printed on the page.
#   8. "Send a test" in demo mode sends nothing
#
# IT NEVER TOUCHES THE HOUSEHOLD AND SENDS NOTHING: its own database, the
# dashboard in demo mode (every shell-out a no-op) on a loopback port,
# connected as a login role IN ROLE kids_app. The addresses are never contacted.
#
#   sudo not required. Needs docker, node, curl and a running postgres
#   container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_notifyapi_test_$$"
ROLE="genkan_notifyapi_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
DP=$(( 24000 + $$ % 8000 ))
for _t in docker node curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
PIDS=()
cleanup(){
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a database of its own, a dashboard on it =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$DP DASH_TOKEN=genkan-demo \
  QUIZ_DIR="$R/portal/quizzes" GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$DP/" && break; sleep 0.2; done
curl -s -o /dev/null "http://127.0.0.1:$DP/" && ok "dashboard answering, as a kids_app login" || { bad "dashboard did not start"; tail -n 5 "$WORK/dash.log"; exit 1; }

# api <json>: POST to /api/notify with the token. Prints "<http code> <reply>".
# A different visitor address each time, so the demo's POST budget per
# visitor never decides a result here.
V=0
api(){ V=$((V+1)); curl -s -o "$WORK/reply" -w '%{http_code} ' -H 'content-type: application/json' -H 'x-dash-token: genkan-demo' \
         -H "cf-connecting-ip: 198.51.$((V / 250)).$((V % 250 + 1))" -d "$1" "http://127.0.0.1:$DP/api/notify"; cat "$WORK/reply"; }
okreply(){ grep -q '"ok":true' <<<"$1"; }
nroutes(){ sql "SELECT count(*) FROM notify_routes"; }
row(){ sql "SELECT kind||'|'||target||'|'||coalesce(token,'-')||'|'||min_severity||'|'||array_to_string(categories,',')||'|'||coalesce(quiet_start_min::text,'-')||'|'||coalesce(quiet_end_min::text,'-')||'|'||quiet_urgent||'|'||include_detail||'|'||enabled FROM notify_routes WHERE name='$1'"; }

echo "== 1. behind the token =="
code=$(curl -s -o /dev/null -w '%{http_code}' -H 'content-type: application/json' -H 'cf-connecting-ip: 198.51.100.9' \
       -d '{"action":"add","name":"sneaky","kind":"ntfy","target":"https://ntfy.example/sneaky"}' "http://127.0.0.1:$DP/api/notify")
[ "$code" = 403 ] && [ "$(nroutes)" = 0 ] && ok "without the token: 403, and no route" || bad "no token: HTTP $code, $(nroutes) routes"

echo "== 2. a route added on the page is stored as asked =="
o=$(api '{"action":"add","name":"phone","kind":"ntfy","target":"https://ntfy.example/kids-topic-7f3a9c","token":"tk_secret_123","severity":"urgent","categories":"segment, guard","quiet":"21:30-07:00","quietUrgent":false,"detail":true}')
okreply "$o" && [ "$(row phone)" = "ntfy|https://ntfy.example/kids-topic-7f3a9c|tk_secret_123|urgent|segment,guard|1290|420|false|true|true" ] \
  && ok "kind, address, token, severity, categories, quiet hours (21:30 is 1290, 07:00 is 420), urgent-in-quiet and detail, all as asked" \
  || bad "added route: $o / $(row phone)"
o=$(api '{"action":"add","name":"plain","kind":"webhook","target":"https://hooks.example/genkan"}')
okreply "$o" && [ "$(row plain)" = "webhook|https://hooks.example/genkan|-|warn||-|-|true|false|true" ] \
  && ok "left out: no token, warn, every category, no quiet hours, urgent still goes through, no detail" \
  || bad "defaults: $o / $(row plain)"

echo "== 3. what the page refuses changes nothing =="
before="$(nroutes)|$(row phone)|$(row plain)"
n=0; k=0
while IFS='|' read -r what body; do
  k=$((k+1)); o=$(api "$body")
  if ! okreply "$o" && [ "$(nroutes)|$(row phone)|$(row plain)" = "$before" ]; then n=$((n+1)); else bad "not refused: $what ($o)"; fi
done <<'REFUSE'
a name with a space|{"action":"add","name":"my phone","kind":"ntfy","target":"https://ntfy.example/t1"}
a name of 33 characters|{"action":"add","name":"abcdefghijabcdefghijabcdefghijabc","kind":"ntfy","target":"https://ntfy.example/t1"}
a severity that is not a choice|{"action":"add","name":"x1","kind":"ntfy","target":"https://ntfy.example/t1","severity":"loud"}
an email route, documented and not built|{"action":"add","name":"x2","kind":"email","target":"https://mail.example/t1"}
a javascript: address|{"action":"add","name":"x3","kind":"webhook","target":"javascript:alert(1)"}
an address with a quote in it|{"action":"add","name":"x4","kind":"webhook","target":"https://hooks.example/a'b"}
an address with a space in it|{"action":"add","name":"x5","kind":"webhook","target":"https://hooks.example/a b"}
categories in capitals|{"action":"add","name":"x6","kind":"ntfy","target":"https://ntfy.example/t1","categories":"Segment"}
quiet hours at 24:00|{"action":"add","name":"x7","kind":"ntfy","target":"https://ntfy.example/t1","quiet":"24:00-07:00"}
quiet hours that are not times|{"action":"add","name":"x8","kind":"ntfy","target":"https://ntfy.example/t1","quiet":"bedtime"}
a second route called phone|{"action":"add","name":"phone","kind":"webhook","target":"https://hooks.example/other"}
editing a route that is not there|{"action":"save","name":"nobody","severity":"warn"}
editing to a javascript: address|{"action":"save","name":"phone","severity":"urgent","categories":"segment,guard","quiet":"21:30-07:00","quietUrgent":false,"detail":true,"target":"javascript:alert(1)"}
switching off a route that is not there|{"action":"toggle","name":"nobody","enabled":false}
removing a route that is not there|{"action":"remove","name":"nobody"}
an action that does not exist|{"action":"redirect","name":"phone","target":"https://evil.example/"}
REFUSE
[ "$n" = "$k" ] && ok "all $k refused, and not one of them changed a route"

echo "== 4. the page and genkan-notify agree on addresses =="
# genkan-notify add reads the address on stdin, so it never sits in argv. Each
# address is offered to both, under a fresh name, and both answers compared.
cli(){ printf '%s\n' "$2" | GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG" bash "$R/bin/genkan-notify" add webhook "$1" >/dev/null 2>&1; }
agree=0; total=0; i=0; both=0
while IFS= read -r t; do
  i=$((i+1)); total=$((total+1))
  web=no; okreply "$(api "$(node -e 'console.log(JSON.stringify({action:"add",name:"w"+process.argv[1],kind:"webhook",target:process.argv[2]}))' "$i" "$t")")" && web=yes
  term=no; cli "c$i" "$t" && term=yes
  [ "$web" = "$term" ] && agree=$((agree+1)) || bad "they disagree on '$t': the page says $web, genkan-notify says $term"
  [ "$web$term" = yesyes ] && both=$((both+1))
done <<'ADDRS'
https://hooks.example/genkan
http://ha.local:8123/api/webhook/abc
https://user:pass@hooks.example/x
https://ntfy.example/topic?priority=5&tags=x
https://h.e/
https://h.e
ftp://files.example/drop
https://hooks.example/a b
https://hooks.example/a"b
https://hooks.example/a<b>
https://hooks.example/$(id)
ADDRS
long="https://hooks.example/$(printf 'a%.0s' $(seq 1 378))"
for t in "$long" "${long}x"; do
  i=$((i+1)); total=$((total+1))
  web=no; okreply "$(api "{\"action\":\"add\",\"name\":\"w$i\",\"kind\":\"webhook\",\"target\":\"$t\"}")" && web=yes
  term=no; cli "c$i" "$t" && term=yes
  [ "$web" = "$term" ] && agree=$((agree+1)) || bad "they disagree on a ${#t}-character address: the page says $web, genkan-notify says $term"
  [ "$web$term" = yesyes ] && both=$((both+1))
done
[ "$agree" = "$total" ] && ok "the same answer from both on all $total addresses, credentials, a space, a quote, \$(id), and 400 against 401 characters included"
# Agreement means nothing if one side refused everything for some other reason.
[ "$both" = 7 ] && ok "and both accepted the seven good ones (the 400-character one among them)" || bad "both accepted $both of the 7 good addresses"
sql "DELETE FROM notify_routes WHERE name ~ '^[wc][0-9]+$'" >/dev/null

echo "== 5. editing keeps what it was not given =="
o=$(api '{"action":"save","name":"phone","severity":"warn","categories":"","quiet":"22:00-06:30","quietUrgent":true,"detail":false,"target":"","token":""}')
okreply "$o" && [ "$(row phone)" = "ntfy|https://ntfy.example/kids-topic-7f3a9c|tk_secret_123|warn||1320|390|true|false|true" ] \
  && ok "new quiet hours and severity; the address and the token, left empty, are kept" || bad "edit: $o / $(row phone)"
o=$(api '{"action":"save","name":"phone","severity":"warn","quiet":"","target":"https://ntfy.example/new-topic-99","token":"tk_new_456"}')
okreply "$o" && [ "$(sql "SELECT target||'|'||token||'|'||coalesce(quiet_start_min::text,'-') FROM notify_routes WHERE name='phone'")" = "https://ntfy.example/new-topic-99|tk_new_456|-" ] \
  && ok "a new address and a new token replace the old; empty quiet hours means none" || bad "edit with new values: $o / $(row phone)"

echo "== 6. off, on and remove =="
o=$(api '{"action":"toggle","name":"phone","enabled":false}')
[ "$(sql "SELECT name||'='||enabled FROM notify_routes ORDER BY name" | tr '\n' ' ')" = "phone=false plain=true " ] \
  && ok "off switches off that route only" || bad "toggle off: $o"
o=$(api '{"action":"toggle","name":"phone","enabled":"true"}')
[ "$(sql "SELECT enabled FROM notify_routes WHERE name='phone'")" = t ] && ok "and on again" || bad "toggle on: $o"

echo "== 7. the page shows scheme and host, never the rest =="
for t in "https://alice:hunter2pass@hooks.example/hook-path-secret" "https://ntfy.example?topic=qwerty-topic-secret" "https://ntfy.example#frag-topic-secret"; do
  i=$((i+1)); api "{\"action\":\"add\",\"name\":\"leak$i\",\"kind\":\"webhook\",\"target\":\"$t\",\"token\":\"tok-$i-secret\"}" >/dev/null
done
curl -s "http://127.0.0.1:$DP/notify" -o "$WORK/page"
grep -q 'to https://hooks.example<' "$WORK/page" && grep -q 'to https://ntfy.example<' "$WORK/page" \
  && ok "the page still tells routes apart by their host" || bad "hosts not shown: $(grep -o 'to [^<]*<' "$WORK/page" | head -5 | tr '\n' ' ')"
leaks=$(grep -oE 'hunter2pass|alice|hook-path-secret|qwerty-topic-secret|frag-topic-secret|new-topic-99|kids-topic-7f3a9c|tk_new_456|tk_secret_123|tok-[0-9]+-secret' "$WORK/page" | sort -u | tr '\n' ' ')
[ -z "$leaks" ] && ok "no password, path, topic, fragment or token from any route is on the page" || bad "on the page: $leaks"

echo "== 7b. routes with no web address say what they are =="
# Added the way genkan-notify adds them; the page cannot make either kind.
sql "INSERT INTO notify_routes(name,kind,target) VALUES ('texts','command','/etc/genkan/notify.d/family-texts'),('phone-9','webpush','webpush:9')" >/dev/null
curl -s "http://127.0.0.1:$DP/notify" -o "$WORK/page"
grep -q 'command to the program family-texts on this box<' "$WORK/page" && grep -q 'webpush to a phone with the dashboard installed<' "$WORK/page" \
  && ok "a command route names its program, a phone route says it is a phone" || bad "kinds shown as: $(grep -o '\(command\|webpush\) to [^<]*<' "$WORK/page" | tr '\n' ' ')"
grep -q 'notify.d/family-texts\|an address Genkan cannot read' "$WORK/page" && bad "the page shows the program's path or 'cannot read'" || ok "and no path, and no 'an address Genkan cannot read'"
sid=$(sql "INSERT INTO push_subscriptions(endpoint,p256dh,auth,label) VALUES ('https://fcm.googleapis.com/fcm/send/x9','p','a','Kitchen phone') RETURNING id" | head -1)
sql "UPDATE notify_routes SET target='webpush:$sid' WHERE name='phone-9'" >/dev/null
o=$(api '{"action":"save","name":"phone-9","severity":"warn","categories":[],"target":"https://hooks.example/x"}')
[ "$(sql "SELECT target FROM notify_routes WHERE name='phone-9'")" = "webpush:$sid" ] && case "$o" in 400*"no address to change"*) true;; *) false;; esac \
  && ok "a phone's route cannot be given a web address (it would lose the phone)" || bad "phone route address changed: $o / $(sql "SELECT target FROM notify_routes WHERE name='phone-9'")"
o=$(api '{"action":"remove","name":"phone-9"}')
[ "$(sql "SELECT count(*) FROM push_subscriptions WHERE id=$sid")" = 0 ] && ok "removing a phone's route signs the phone off too, so the card does not still list it" || bad "the sign-up stayed: $o"
sql "DELETE FROM notify_routes WHERE name IN ('texts','phone-9')" >/dev/null

echo "== 8. a test in demo mode sends nothing =="
o=$(api '{"action":"test","name":"phone"}')
[ "$(sql "SELECT count(*) FROM notify_log")" = 0 ] && ok "\"Send a test\" answers ($(head -c 60 <<<"${o#* }")) and nothing was sent or logged" || bad "a test in demo mode: $o"
o=$(api '{"action":"remove","name":"plain"}')
[ "$(sql "SELECT count(*) FROM notify_routes WHERE name='plain'")|$(sql "SELECT count(*) FROM notify_routes WHERE name='phone'")" = "0|1" ] \
  && ok "remove takes that route and leaves the others" || bad "remove: $o"

grep -q "permission denied" "$WORK/dash.log" && bad "kids_app was refused something: $(grep -m2 'permission denied' "$WORK/dash.log")" \
  || ok "all of it as kids_app, with nothing refused"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
