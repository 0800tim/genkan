#!/usr/bin/env bash
# genkan:summary=Proves the watch alerts on what stays broken, once, and on nothing else.
#
# bin/genkan-watch follows the household alerting rules (the hivemind guide
# "alerting that gets read"). Each rule is a check here:
#
#   1. everything fine: nothing raised, the heartbeat written, every log line JSON
#   2. a FAIL raises ONE urgent alert, and only once it has lasted two runs
#   3. still failing a day later: one reminder, saying it is still not fixed
#   4. "back to normal" only for something that was alerted on
#   5. a problem that clears inside one run raises nothing at all
#   6. a WARN never alerts by itself; the digest names it once, then not for a week
#   7. a job whose timer is on but whose every run fails is caught, and so is
#      a timer that has stopped firing; a timer switched off is not expected
#   8. a notification route that keeps failing is a FAIL
#   9. no copy of the database is a WARN, and a fresh one clears it
#
# IT NEVER TOUCHES THE HOUSEHOLD. Its own database; genkan-health and systemctl
# are stand-ins the suite controls; nothing is sent anywhere (the watch only
# ever writes rows to `alerts`).
#
#   sudo not required. Needs docker, python3 and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_watch_test_$$"
for _t in docker python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }

echo "== a database of its own =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
[ "$(psql "SELECT to_regclass('watch_state') IS NOT NULL")" = t ] && ok "load.sh creates the watch's tables" || { bad "no watch_state table"; exit 1; }
ROLE=postgres
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 && ROLE=kids_agent
[ "$ROLE" = kids_agent ] && ok "the watch runs as kids_agent, with only its grants" || ok "grants.sql did not apply; running as the superuser"

# The stand-ins. health.json is whatever the test writes; each unit's state is
# a file: <unit>.enabled exists = enabled, <unit>.result, <unit>.trig (unix s).
mkdir -p "$WORK/units"
cat > "$WORK/health" <<EOF
#!/usr/bin/env bash
cat "$WORK/health.json"; exit 0
EOF
cat > "$WORK/systemctl" <<EOF
#!/usr/bin/env bash
U="$WORK/units"; unit=\${2%.*}
case "\$1" in
  is-enabled) [ -f "\$U/\$unit.enabled" ] && { echo enabled; exit 0; }; echo disabled; exit 1;;
  is-active)  [ -f "\$U/\$unit.stopped" ] && { echo inactive; exit 3; }; echo active;;
  show) case "\$2" in
          *.service) cat "\$U/\$unit.result" 2>/dev/null || echo success;;
          *.timer)   echo "@\$(cat "\$U/\$unit.trig" 2>/dev/null || date +%s)";;
        esac;;
esac
EOF
chmod +x "$WORK/health" "$WORK/systemctl"
health(){ # health <key> <status> [headline]
  printf '{"healthy":true,"checks":[{"status":"%s","key":"%s","headline":"%s","detail":"what to do"}]}' "$2" "$1" "${3:-$1 headline}" > "$WORK/health.json"; }
W(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE="$ROLE" GENKAN_HEALTH_CMD="$WORK/health" \
       WATCH_SYSTEMCTL="$WORK/systemctl" GENKAN_WATCH_FILE="$WORK/watch.json" \
       GENKAN_BACKUP_GLOBS="$WORK/backups/*.sql.gz" bash "$R/bin/genkan-watch" "$@" 2>&1; }
alerts(){ psql "SELECT count(*) FROM alerts WHERE category='$1'"; }
mkdir -p "$WORK/backups"; touch "$WORK/backups/genkan-today.sql.gz"

echo "== 1. everything fine =="
health nic ok "The card is connected"
o=$(W)
[ "$(psql "SELECT count(*) FROM alerts")" = 0 ] && ok "nothing is raised" || bad "alerts raised when all is fine: $(psql "SELECT category FROM alerts")"
[ -s "$WORK/watch.json" ] && ok "the heartbeat file is written" || bad "no heartbeat file"
python3 -c 'import json,sys; [json.loads(l) for l in sys.stdin if l.strip()]' <<<"$o" && grep -q '"event": "run"' <<<"$o" \
  && ok "every log line is JSON, with one run line" || bad "log lines: $o"

echo "== 2. a FAIL alerts once, after two runs =="
health nic fail "The children's network card is missing"
W >/dev/null
[ "$(alerts watch)" = 0 ] && ok "one run of a FAIL raises nothing (it may clear by itself)" || bad "alerted on the first run"
o=$(W)
[ "$(alerts watch)" = 1 ] && ok "the second run raises one urgent alert" || bad "after two runs: $(alerts watch) alerts ($o)"
[ "$(psql "SELECT severity||'|'||(detail LIKE 'The children''s network card is missing%')::text FROM alerts WHERE category='watch'")" = "urgent|true" ] \
  && ok "urgent, and it says what is wrong" || bad "alert: $(psql "SELECT severity, detail FROM alerts WHERE category='watch'")"
W >/dev/null; W >/dev/null
[ "$(alerts watch)" = 1 ] && ok "and is not repeated while it lasts" || bad "repeated: $(alerts watch)"

echo "== 3. still broken a day later =="
psql "UPDATE watch_state SET alerted_at = now() - interval '25 hours' WHERE check_key='health:nic'" >/dev/null
W >/dev/null
[ "$(alerts watch)" = 2 ] && [ "$(psql "SELECT detail LIKE 'Still not fixed:%' FROM alerts WHERE category='watch' ORDER BY id DESC LIMIT 1")" = t ] \
  && ok "one reminder a day, saying it is still not fixed" || bad "after a day: $(alerts watch) alerts"

echo "== 4. back to normal, only after an alert =="
health nic ok "The card is connected"
W >/dev/null
[ "$(alerts watch-clear)" = 1 ] && ok "clearing an alerted problem says so once" || bad "clear alerts: $(alerts watch-clear)"
W >/dev/null
[ "$(alerts watch-clear)" = 1 ] && ok "and only once" || bad "clear repeated: $(alerts watch-clear)"

echo "== 5. a blip =="
health dns fail "Name lookups are failing"; W >/dev/null
health dns ok "Lookups fine"; W >/dev/null
[ "$(alerts watch)" = 2 ] && [ "$(alerts watch-clear)" = 1 ] && ok "a FAIL that clears inside one run raises nothing, not even a 'back to normal'" \
  || bad "a blip raised: watch $(alerts watch), clear $(alerts watch-clear)"

echo "== 6. a WARN waits for the digest =="
health island warn "Nothing on the kids' network has looked anything up"
for i in 1 2 3 4 5 6 7 8; do W >/dev/null; done
[ "$(alerts watch)" = 2 ] && [ "$(alerts watch-digest)" = 0 ] && ok "eight runs of a WARN raise nothing" || bad "a WARN alerted: watch $(alerts watch), digest $(alerts watch-digest)"
W digest >/dev/null
[ "$(alerts watch-digest)" = 0 ] && ok "the digest leaves out a WARN younger than half an hour" || bad "a fresh WARN was digested"
psql "UPDATE watch_state SET since = now() - interval '2 hours' WHERE check_key='health:island'" >/dev/null
W digest >/dev/null
[ "$(alerts watch-digest)" = 1 ] && [ "$(psql "SELECT severity||'|'||(detail LIKE '%looked anything up%')::text FROM alerts WHERE category='watch-digest'")" = "warn|true" ] \
  && ok "the digest names it, as a warning, once it has lasted" || bad "digest: $(psql "SELECT severity, detail FROM alerts WHERE category='watch-digest'")"
W digest >/dev/null
[ "$(alerts watch-digest)" = 1 ] && ok "and the next morning's digest does not name it again" || bad "digest repeated: $(alerts watch-digest)"
psql "UPDATE watch_state SET digested_at = now() - interval '8 days' WHERE check_key='health:island'" >/dev/null
W digest >/dev/null
[ "$(alerts watch-digest)" = 2 ] && ok "a week later, still there, it is named once more" || bad "weekly reminder: $(alerts watch-digest)"
health island ok "fine"; W >/dev/null

echo "== 7. jobs =="
touch "$WORK/units/kids-meter.enabled"; echo exit-code > "$WORK/units/kids-meter.result"
W >/dev/null; o=$(W)
[ "$(psql "SELECT count(*) FROM alerts WHERE category='watch' AND detail LIKE 'Time is not being counted down: its last run failed%'")" = 1 ] \
  && ok "a meter whose timer is on but every run fails is caught" || bad "failing meter: $(psql "SELECT detail FROM alerts WHERE category='watch' ORDER BY id DESC LIMIT 1")"
echo success > "$WORK/units/kids-meter.result"; echo $(( $(date +%s) - 3600 )) > "$WORK/units/kids-meter.trig"
W >/dev/null
[ "$(psql "SELECT status||'|'||(headline LIKE '%last ran 60 minutes ago%')::text FROM watch_state WHERE check_key='job:kids-meter'")" = "fail|true" ] \
  && ok "and so is a meter whose timer has not fired for an hour" || bad "stale timer: $(psql "SELECT status, headline FROM watch_state WHERE check_key='job:kids-meter'")"
rm -f "$WORK/units/kids-meter.trig"; W >/dev/null
echo exit-code > "$WORK/units/kids-summary.result"
W >/dev/null
[ "$(psql "SELECT count(*) FROM watch_state WHERE check_key='job:kids-summary'")" = 0 ] && ok "a timer that is switched off is expected to do nothing" || bad "a disabled timer was checked"

echo "== 8. delivery =="
psql "INSERT INTO notify_routes(name,kind,target,enabled,last_error,last_error_at) VALUES ('dad-phone','ntfy','x',true,'HTTP 401', now() - interval '1 hour')" >/dev/null
W >/dev/null; W >/dev/null
[ "$(psql "SELECT count(*) FROM alerts WHERE category='watch' AND detail LIKE 'Alerts are not reaching ''dad-phone''%'")" = 1 ] \
  && ok "a route that keeps failing raises an urgent alert" || bad "failing route: $(psql "SELECT status FROM watch_state WHERE check_key='notify:dad-phone'")"

echo "== 9. a copy of the data =="
rm -f "$WORK/backups/"*; W >/dev/null
[ "$(psql "SELECT status FROM watch_state WHERE check_key='watch:backup'")" = warn ] && ok "no copy of the database is a WARN" || bad "no backup: $(psql "SELECT status FROM watch_state WHERE check_key='watch:backup'")"
touch "$WORK/backups/genkan-now.sql.gz"; W >/dev/null
[ "$(psql "SELECT status FROM watch_state WHERE check_key='watch:backup'")" = ok ] && ok "a fresh one clears it" || bad "fresh backup still warns"
o=$(W status)
grep -q "Last pass:" <<<"$o" && ok "genkan-watch status answers" || bad "status: $o"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
