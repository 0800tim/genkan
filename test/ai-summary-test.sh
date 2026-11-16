#!/usr/bin/env bash
# genkan:summary=Proves what the nightly AI note would send out of the house, and that it sends nothing when it should not.
#
# The nightly note (bin/genkan-kid-summary, dashboard/kid-summary.mjs) is the
# one part of Genkan that can make an outbound request, so its promises are
# privacy promises (PRIVACY-CHARTER.md P1, kid-insights.mjs aiBrief):
#
#   1. switched off, it sends nothing and writes nothing
#   2. --dry-run shows the brief and sends nothing
#   3. what is sent carries no name, no device label, no hardware or network
#      address and no time of day, only counts and a date
#   4. a quiet day, a day already written, and the public demo send nothing
#   5. the journal lines name a child by number, never by name
#
# HOW IT KNOWS WHAT WAS SENT. GENKAN_CLAUDE_BIN points the worker at a fake
# `claude` in a temporary directory, which writes down exactly what it was
# handed and answers like the real one. Nothing leaves this machine: HOME is a
# temporary directory too, and the suite refuses to start if a real claude
# could still be found on the PATH the worker would use.
#
#   sudo not required. Needs docker, node and a running postgres container
#   publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_aisum_test_$$"
ROLE="genkan_aisum_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
for _t in docker node python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }

# The fake model. Every call leaves sent.N (what came in on stdin) and args.N.
mkdir -p "$WORK/home" "$WORK/calls"
cat > "$WORK/fake-claude" <<EOF
#!/usr/bin/env bash
n=\$(ls "$WORK/calls" | grep -c '^sent\.' || true); n=\$((n+1))
printf '%s\n' "\$@" > "$WORK/calls/args.\$n"
cat > "$WORK/calls/sent.\$n"
printf '%s' '{"type":"result","subtype":"success","is_error":false,"result":"What went well\\nA fake note.","usage":{"input_tokens":321,"output_tokens":54},"modelUsage":{"fake-model":{}}}'
EOF
chmod +x "$WORK/fake-claude"
SAFE_PATH="$(dirname "$(command -v node)"):/usr/bin:/bin"
if HOME="$WORK/home" PATH="$WORK/home/.local/bin:$SAFE_PATH" command -v claude >/dev/null 2>&1; then
  echo "REFUSING: a real claude is reachable on the worker's PATH ($SAFE_PATH), so a mistake here could send something"; exit 1
fi
ok "no real claude is reachable from the worker's PATH and HOME"
calls(){ ls "$WORK/calls" | grep -c '^sent\.' || true; }

echo "== a throwaway database, one invented child with a busy day =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
psql "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null || { echo "could not create $ROLE"; exit 1; }
NAME="Zephyrine"; LABEL="zephyrines-secret-tablet"; MAC="02:5e:c4:e7:00:77"; IP="192.168.60.77"
psql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('$NAME',11,'child','standard'),('Quietkid',9,'child','standard');
      INSERT INTO devices(mac,reserved_ip,child_id,label,kind)
        SELECT '$MAC','$IP',id,'$LABEL','tablet' FROM children WHERE name='$NAME';
      INSERT INTO dns_log(ts,device_id,client_ip,domain,action)
        SELECT CURRENT_DATE - 1 + make_interval(hours => h, mins => 13), d.id, '$IP', dom, act
          FROM devices d,
               (VALUES ('www.youtube.com','allowed'),('roblox.com','allowed'),('en.wikipedia.org','allowed'),('pornhub.com','blocked')) v(dom,act),
               generate_series(8,22) h
         WHERE d.label='$LABEL';
      INSERT INTO quiz_rounds(ts,child_id,bank_id,asked,correct,passed,minutes)
        SELECT CURRENT_DATE - 1 + interval '16 hours 41 minutes', id, 'astronomy', 10, 9, true, 10 FROM children WHERE name='$NAME';
      INSERT INTO time_events(ts,child_id,minutes,kind,reason,by)
        SELECT CURRENT_DATE - 1 + interval '16 hours 41 minutes', id, 10, 'earn', 'quiz:astronomy', 'portal' FROM children WHERE name='$NAME';" >/dev/null
CID=$(psql "SELECT id FROM children WHERE name='$NAME'")
[ "$(psql "SELECT count(*) FROM dns_log")" -gt 0 ] && ok "$NAME had $(psql "SELECT count(*) FROM dns_log") lookups and a passed quiz yesterday; Quietkid had nothing" \
  || { bad "could not seed the day"; exit 1; }

# A bare environment, so nothing of this shell's (a real HOME, secrets.env's
# variables) reaches the worker. tools/coverage.sh's three are passed through.
worker(){ ( cd "$R/dashboard" && env -i HOME="$WORK/home" PATH="$SAFE_PATH" GENKAN_CLAUDE_BIN="$WORK/fake-claude" \
            KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" \
            ${BASH_ENV:+BASH_ENV="$BASH_ENV"} ${NODE_V8_COVERAGE:+NODE_V8_COVERAGE="$NODE_V8_COVERAGE"} \
            ${NODE_OPTIONS:+NODE_OPTIONS="$NODE_OPTIONS"} "$@" ) 2>&1; }
rows(){ psql "SELECT count(*) FROM kid_summaries"; }

echo "== 1. switched off, nothing is sent or written =="
o=$(worker node kid-summary.mjs)
grep -q "switched off" <<<"$o" && ok "the worker says it is switched off" || bad "switched off: $o"
[ "$(calls)" = 0 ] && [ "$(rows)" = 0 ] && ok "and nothing was sent and nothing stored" || bad "while off: $(calls) sent, $(rows) stored"

psql "UPDATE ai_summary_settings SET enabled=true" >/dev/null
echo "== 2. --dry-run shows the brief and sends nothing =="
o=$(worker node kid-summary.mjs --dry-run)
grep -q '"what_this_is"' <<<"$o" && ok "the dry run prints the brief" || bad "dry run printed no brief: $(head -3 <<<"$o")"
[ "$(calls)" = 0 ] && [ "$(rows)" = 0 ] && ok "and sends and stores nothing" || bad "dry run: $(calls) sent, $(rows) stored"

echo "== 3. what is sent =="
o=$(worker bash "$R/bin/genkan-kid-summary")
[ "$(calls)" = 1 ] && ok "switched on, one child with a day to describe means exactly one request" || bad "requests made: $(calls) ($o)"
S="$WORK/calls/sent.1"
if [ -f "$S" ]; then
  for secret in "$NAME" "$LABEL" "$MAC" "$IP" "192.168."; do
    grep -qiF -- "$secret" "$S" && bad "the request contains '$secret'"
  done
  grep -qiF -- "$NAME" "$S" || grep -qiF -- "$LABEL" "$S" || grep -qiF -- "$MAC" "$S" || grep -qF -- "$IP" "$S" \
    || ok "no name, no device label, no MAC and no address in what was sent"
  grep -qE '[0-9]{2}:[0-9]{2}|T[0-9]{2}' "$S" && bad "a time of day was sent: $(grep -oE '.{20}[0-9]{2}:[0-9]{2}.{5}' "$S" | head -1)" \
    || ok "no time of day in it, only a date"
  python3 - "$S" "$CID" <<'PY' && ok "it is the brief: counts, the child's age, and the period" || bad "the request was not the expected brief"
import json, sys
t = open(sys.argv[1]).read()
b = json.loads(t[t.index("{"):])
assert b["period"] == "day" and b["child"] == {"age": 11, "filter_level": "standard"}, b["child"]
assert b["this_period"]["learning"]["quiz_rounds_passed"] == 1
assert len(t) / 3.4 < 1700
PY
  grep -q -- "--model" "$WORK/calls/args.1" && grep -q "haiku" "$WORK/calls/args.1" && ok "and it went to the household's chosen model (the default, Haiku)" \
    || bad "model args: $(tr '\n' ' ' < "$WORK/calls/args.1")"
fi
[ "$(psql "SELECT count(*) FROM kid_summaries WHERE child_id=$CID AND period='day' AND complete AND summary LIKE 'What went well%'")" = 1 ] \
  && ok "the note that came back is stored against the child and the day" || bad "stored: $(psql "SELECT child_id, period, day, complete FROM kid_summaries")"
psql "SELECT brief FROM kid_summaries WHERE child_id=$CID AND period='day'" > "$WORK/stored.json"
python3 -c 'import json,sys; t=open(sys.argv[1]).read(); assert json.loads(t[t.index("{"):]) == json.load(open(sys.argv[2]))' "$S" "$WORK/stored.json" 2>/dev/null \
  && ok "with the exact brief that was sent beside it" || bad "the stored brief is not what was sent"
grep -qiF -- "$NAME" <<<"$o" && bad "the journal line names the child: $(grep -iF -- "$NAME" <<<"$o" | head -1)" || ok "the journal says 'child $CID', never the name"
grep -q "Quietkid\|child $(psql "SELECT id FROM children WHERE name='Quietkid'"): .*nothing recorded" <<<"$o" && ok "the quiet child is skipped, costing nothing" || bad "quiet child: $o"

echo "== 4. already written, and the demo, send nothing =="
o=$(worker node kid-summary.mjs)
[ "$(calls)" = 1 ] && grep -q "already written" <<<"$o" && ok "a second run the same night sends nothing" || bad "second run: $(calls) sent ($o)"
o=$(worker env GENKAN_DEMO=1 node kid-summary.mjs --force)
[ "$(calls)" = 1 ] && ok "the public demo refuses to send, even with --force" || bad "the demo sent something: $(calls)"
o=$(worker node kid-summary.mjs --date "2026-10-01'; DROP TABLE children;--")
[ "$(psql "SELECT count(*) FROM children WHERE name IN ('$NAME','Quietkid')")" = 2 ] && grep -q "YYYY-MM-DD" <<<"$o" && ok "a --date that is not a date is refused" || bad "--date: $o"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
