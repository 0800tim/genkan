#!/usr/bin/env bash
# genkan:summary=genkan-quiz-suggest: the briefing for writing quizzes, read only, and nothing on the watch list in it.
#
# bin/genkan-quiz-suggest prints what a child has been doing and looking up, as
# a briefing a parent may paste to their own AI agent to write new banks. No
# suite ran it. This proves, against a database and a bank directory of its own:
#
#   1. with no name, it lists the children (and only children)
#   2. the briefing: the banks and how they go, the ones never opened, the
#      questions they keep getting wrong (with the prompt), the curiosity signal
#   3. the curiosity signal leaves out known services, blocked lookups, old
#      lookups, and anything on the watch list (flag_domains): a care signal
#      is never handed to an agent as a quiz topic
#   4. --days and --top do what they say; bad arguments and names are refused
#   5. it changes nothing, and runs as kids_agent without a refused read
#
# IT NEVER TOUCHES THE HOUSEHOLD: GENKAN_DB is a throwaway database (the script
# read only KIDS_DB until 2026-10-20, so this suite would have been briefed
# from the household's; it is not run against the old script for that reason).
#
#   sudo not required. Needs docker and python3.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_quizsuggest_test_$$"
for _t in docker python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }
QD="$WORK/quizzes"; mkdir -p "$QD"
for b in times-tables astronomy; do cp "$R/portal/quizzes/$b.json" "$QD/"; done
QS(){ QUIZ_DIR="$QD" PG_CONTAINER="$PG" GENKAN_DB="$DB" KIDS_DB=genkan-test-not-this-one GENKAN_DB_ROLE=kids_agent \
        bash "$R/bin/genkan-quiz-suggest" "$@" 2>&1; }

echo "== a database of its own, with one child's history =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -3; echo "schema load failed"; exit 1; }
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Moana',10,'child','young'),('Nana',70,'guest-adult','guest');
     INSERT INTO devices(child_id,label,mac,reserved_ip,is_active) SELECT id,'Moana tablet','02:00:00:dd:00:01','192.168.60.21',true FROM children WHERE name='Moana';" >/dev/null
M=$(sql "SELECT id FROM children WHERE name='Moana'"); D=$(sql "SELECT id FROM devices WHERE child_id=$M")
Q=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["questions"][0]["id"])' "$QD/times-tables.json")
P=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["questions"][0]["prompt"])' "$QD/times-tables.json")
# Five rounds of times tables, the same question wrong four times out of five.
for i in 1 2 3 4 5; do
  rid=$(sql "INSERT INTO quiz_rounds(ts,child_id,bank_id,asked,correct,passed,minutes) VALUES (now() - interval '$i days',$M,'times-tables',10,7,false,0) RETURNING id" | head -1)
  sql "INSERT INTO quiz_answers(round_id,seq,question_id,difficulty,correct) VALUES ($rid,1,'$Q',1,$([ "$i" = 1 ] && echo true || echo false))" >/dev/null
done
# Lookups: a site looked up five times (curiosity), a known service, a blocked
# one, an old one, and one on the watch list.
sql "INSERT INTO flag_domains(pattern,category,severity,note) VALUES ('worry-forum.example','self-harm','urgent','a test pattern');
     INSERT INTO service_domains(service_id,domain) SELECT id,'videoapp.example' FROM services LIMIT 1;" >/dev/null 2>&1
for dom in volcanoes.example volcanoes.example volcanoes.example volcanoes.example volcanoes.example \
           sharks.example sharks.example sharks.example \
           videoapp.example videoapp.example videoapp.example \
           worry-forum.example worry-forum.example worry-forum.example worry-forum.example; do
  sql "INSERT INTO dns_log(ts,device_id,client_ip,domain,action) VALUES (now() - interval '2 days',$D,'192.168.60.21','$dom','allowed')" >/dev/null
done
for i in 1 2 3 4; do sql "INSERT INTO dns_log(ts,device_id,client_ip,domain,action) VALUES (now() - interval '2 days',$D,'192.168.60.21','blockedsite.example','blocked'),
                                                                                       (now() - interval '50 days',$D,'192.168.60.21','oldtopic.example','allowed')" >/dev/null; done
[ -n "$M" ] && [ -n "$D" ] && ok "a made-up child, five quiz rounds, and a fortnight of lookups" || { bad "seeding failed"; exit 1; }
snapshot(){ sql "SELECT (SELECT count(*) FROM quiz_rounds)||'|'||(SELECT count(*) FROM quiz_answers)||'|'||(SELECT count(*) FROM dns_log)||'|'||(SELECT count(*) FROM children)||'|'||(SELECT count(*) FROM quiz_settings)||'|'||(SELECT count(*) FROM block_events)"; }
before=$(snapshot)

echo "== 1. with no name =="
o=$(QS)
grep -q "Moana, 10" <<<"$o" && ! grep -q "Nana" <<<"$o" && ok "it lists the children, and not a visiting grandparent" || bad "no-name list: $o"

echo "== 2. the briefing =="
o=$(QS Moana); rc=$?
[ "$rc" = 0 ] && grep -q "^Moana, aged 10, on the young filter level" <<<"$o" && ok "a briefing for Moana, saying who and which filter level" || bad "briefing head: rc $rc $(head -3 <<<"$o")"
grep -E "^  times-tables +yes" <<<"$o" | grep -qE " 5 +0 " && ok "times tables: on her list, five rounds, none passed" || bad "bank table: $(grep times-tables <<<"$o" | head -2)"
sed -n '/^== Banks they have never opened/,/^== How/p' <<<"$o" | grep -q "astronomy" && ok "astronomy is a bank she has never opened" || bad "never opened: $(sed -n '/never opened/,/^==/p' <<<"$o")"
grep -qF "$Q" <<<"$o" && grep -qF "1/5" <<<"$o" && grep -qF "${P:0:20}" <<<"$o" \
  && ok "the question she keeps getting wrong, 1 of 5, with its prompt from the bank file" || bad "stuck question: $(sed -n '/keep getting wrong/,/^==/p' <<<"$o")"

echo "== 3. what goes into the curiosity signal =="
cur=$(sed -n '/What they have been reading about/,/^== Services/p' <<<"$o")
grep -qE "5  volcanoes.example" <<<"$cur" && grep -qE "3  sharks.example" <<<"$cur" && ok "the sites she kept going back to, counted" || bad "curiosity: $cur"
! grep -q "videoapp.example" <<<"$cur" && ok "not a known service" || bad "a service was listed as curiosity"
! grep -q "blockedsite.example" <<<"$cur" && ok "not a lookup the filter blocked" || bad "a blocked lookup was listed"
! grep -q "oldtopic.example" <<<"$cur" && ok "not one from before the window" || bad "an old lookup was listed"
! grep -q "worry-forum" <<<"$o" && ok "and nothing on the watch list, anywhere in the briefing" || bad "A WATCH-LIST LOOKUP IS IN THE BRIEFING: $(grep worry-forum <<<"$o")"

echo "== 4. --days, --top, and what is refused =="
o=$(QS Moana --days 90); grep -q "oldtopic.example" <<<"$o" && ok "--days 90 takes in the older lookup" || bad "--days 90: $(sed -n '/reading about/,/^== Services/p' <<<"$o")"
o=$(QS Moana --top 1); [ "$(sed -n '/What they have been reading about/,/^== Services/p' <<<"$o" | grep -cE '^ +[0-9]+  ')" = 1 ] && ok "--top 1 gives one row" || bad "--top 1: $(sed -n '/reading about/,/^== Services/p' <<<"$o")"
o=$(QS Moana --quiet); [ $? = 0 ] && ok "--quiet runs" || bad "--quiet: $o"
for args in "Moana --days 1;drop" "Moana --top x" "Moana --nope" "Moana';--" "Nobody"; do
  o=$(QS $args); [ $? != 0 ] || bad "accepted: $args"
done
o1=$(QS Moana --days "1;drop"); o2=$(QS "Moana';--"); o3=$(QS Nobody)
grep -q "must be a whole number" <<<"$o1" && grep -q "bad name" <<<"$o2" && grep -q "unknown child" <<<"$o3" \
  && ok "a bad window, a quote in a name, an unknown flag and an unknown child are refused" || bad "refusals: $o1 | $o2 | $o3"

echo "== 5. it changes nothing =="
[ "$(snapshot)" = "$before" ] && ok "every table it reads has the same rows after all of that" || bad "something changed: $before -> $(snapshot)"
o=$(QS Moana)
! grep -q "could not read this" <<<"$o" && ok "and kids_agent may read every section" || bad "kids_agent refused: $(grep 'could not read' <<<"$o")"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
