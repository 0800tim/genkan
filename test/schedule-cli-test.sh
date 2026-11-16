#!/usr/bin/env bash
# genkan:summary=genkan-schedule's verbs as a parent types them: set, show, disable, enable, tonight, holiday, holiday late, holiday clear, clear.
#
# test/schedule-test.sh proves the window arithmetic and the worker's rules
# against rows it writes itself. Until 2026-10-21 most of the verbs a parent
# actually types had never been run by any suite. This sets a bedtime that is
# in force right now, with the real CLI, and checks what each verb does to
# the block a child would feel:
#
#   1. set: the block lands at once, audited, and show says when it lifts
#   2. disable lifts it and show says disabled; enable puts it back
#   3. a parent's release is honoured; tonight takes the release back, and
#      refuses for a child who is not in a bedtime
#   4. holiday lifts tonight's bedtime; holiday clear brings it back
#   5. holiday late for ONE child moves that child's bedtime and nobody else's
#   6. clear removes the child's bedtimes and lifts the block
#   7. a bad date, a bad name, a day 7, 25:00, an unknown category, an
#      unknown child and an extension of thirteen hours are all refused and
#      change nothing
#   8. a child out of time when bedtime opens is put to bed after the
#      midnight lift or after earning minutes, not given the night; a
#      parent's on still holds
#   9. running out of time during bedtime leaves it a bedtime
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, run as kids_agent, and a
# gateway container name that does not exist.
#
#   sudo not required. Needs docker and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_schedcli_test_$$"
for _t in docker; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; }
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a database of its own, two invented children =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
sql "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -n 5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 \
  || { echo "grants.sql did not apply, so kids_agent cannot be tested"; exit 1; }
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Tama',11,'child','young'),('Hine',14,'child','standard')" >/dev/null
S(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent GW_CONTAINER=genkan-test-no-such-container ADGUARD_PASS="" \
       bash "$R/bin/genkan-schedule" "$@" 2>&1; }
inet(){ sql "SELECT coalesce(blocked::text,'none')||'/'||coalesce(set_by,'') FROM category_state cs JOIN children c ON c.id=cs.child_id WHERE c.name='$1' AND cs.category='internet'"; }
# A bedtime that started half an hour ago and ends in an hour, every night,
# in the household's own time. Days are the night a window STARTS on, so
# "every" keeps this true either side of midnight.
FROM=$(sql "SELECT to_char(now() - interval '30 minutes','HH24:MI')")
TO=$(sql "SELECT to_char(now() + interval '60 minutes','HH24:MI')")
YDAY=$(sql "SELECT (CURRENT_DATE - 1)::text"); TMRW=$(sql "SELECT (CURRENT_DATE + 1)::text")
ok "kids_agent; tonight's test bedtime is $FROM to $TO"

echo "== 1. set =="
o=$(S set Tama every "$FROM" "$TO"); rc=$?
[ "$rc" = 0 ] && [ "$(inet Tama)" = "true/bedtime" ] && ok "set: Tama is off at once, marked bedtime" || bad "set (rc $rc): $o / $(inet Tama)"
[ "$(sql "SELECT count(*) FROM block_events WHERE target_ref='Tama:internet' AND action='off' AND source='schedule'")" = 1 ] \
  && ok "and the block is audited" || bad "no audit row for the bedtime"
S set Hine every "$FROM" "$TO" >/dev/null
o=$(S show Tama)
grep -q "Tama: off now, back at $TO" <<<"$o" && ok "show: \"off now, back at $TO\"" || bad "show: $o"
o=$(S set Tama every "$FROM" "$TO")
[ "$(sql "SELECT count(*) FROM schedules s JOIN children c ON c.id=s.child_id WHERE c.name='Tama'")" = 1 ] \
  && ok "setting the same nights again changes the bedtime, it does not stack a second" || bad "set twice: $(sql "SELECT count(*) FROM schedules")"

echo "== 2. disable, enable =="
o=$(S disable Tama); rc=$?
[ "$rc" = 0 ] && [ "$(inet Tama)" = "false/schedule-lifted" ] && [ "$(inet Hine)" = "true/bedtime" ] \
  && ok "disable lifts Tama's bedtime now, and only Tama's" || bad "disable (rc $rc): $o / Tama $(inet Tama), Hine $(inet Hine)"
grep -q "(disabled)" <<<"$(S show Tama)" && ok "show says disabled" || bad "show after disable: $(S show Tama)"
o=$(S enable Tama); rc=$?
[ "$rc" = 0 ] && [ "$(inet Tama)" = "true/bedtime" ] && ok "enable puts it straight back" || bad "enable (rc $rc): $o / $(inet Tama)"

echo "== 3. a parent's release, and tonight =="
sql "UPDATE category_state SET blocked=false, set_by='agent' FROM children c WHERE c.id=category_state.child_id AND c.name='Tama' AND category='internet'" >/dev/null
S apply >/dev/null
[ "$(inet Tama)" = "false/agent" ] && ok "a parent turned Tama back on: the next run honours it" || bad "the release was not honoured: $(inet Tama)"
o=$(S tonight Tama); rc=$?
[ "$rc" = 0 ] && [ "$(inet Tama)" = "true/bedtime" ] && ok "tonight takes the release back: off again, marked bedtime" || bad "tonight (rc $rc): $o / $(inet Tama)"
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Wiremu',9,'child','young')" >/dev/null
o=$(S tonight Wiremu); rc=$?
[ "$rc" = 1 ] && grep -q "not inside a bedtime window" <<<"$o" && [ "$(inet Wiremu)" = "" ] \
  && ok "tonight for a child with no bedtime now is refused, and blocks nobody" || bad "tonight outside a window (rc $rc): $o / $(inet Wiremu)"

echo "== 4. holiday, holiday clear =="
o=$(S holiday "$YDAY" "$TMRW" "Test break"); rc=$?
[ "$rc" = 0 ] && [ "$(inet Tama)|$(inet Hine)" = "false/schedule-lifted|false/schedule-lifted" ] \
  && ok "holiday: both bedtimes lifted for the break" || bad "holiday (rc $rc): $o / $(inet Tama) $(inet Hine)"
grep -q "Test break" <<<"$(S show)" && ok "show lists the break" || bad "show does not list the break: $(S show)"
o=$(S holiday clear); rc=$?
[ "$rc" = 0 ] && [ "$(inet Tama)|$(inet Hine)" = "true/bedtime|true/bedtime" ] \
  && ok "holiday clear: both back on bedtime now" || bad "holiday clear (rc $rc): $o / $(inet Tama) $(inet Hine)"

echo "== 5. holiday late, for one child =="
o=$(S holiday late "$YDAY" "$TMRW" 120 "Later nights" Hine); rc=$?
[ "$rc" = 0 ] && [ "$(inet Hine)" = "false/schedule-lifted" ] && [ "$(inet Tama)" = "true/bedtime" ] \
  && ok "two hours later for Hine only: Hine is back on, Tama stays off" || bad "holiday late (rc $rc): $o / Hine $(inet Hine), Tama $(inet Tama)"
S holiday clear >/dev/null

echo "== 6. clear =="
o=$(S clear Tama); rc=$?
[ "$rc" = 0 ] && [ "$(sql "SELECT count(*) FROM schedules s JOIN children c ON c.id=s.child_id WHERE c.name='Tama'")" = 0 ] \
  && [ "$(inet Tama)" = "false/schedule-lifted" ] && [ "$(inet Hine)" = "true/bedtime" ] \
  && ok "clear: Tama's bedtimes are gone and Tama is back on; Hine's are untouched" || bad "clear (rc $rc): $o / $(inet Tama) $(inet Hine)"

echo "== 7. refusals change nothing =="
before="$(sql "SELECT count(*) FROM schedules")|$(sql "SELECT count(*) FROM schedule_overrides")|$(sql "SELECT count(*) FROM schedule_extensions")|$(inet Hine)"
n=0; k=0
while IFS='|' read -r what args; do
  k=$((k+1)); eval "set -- $args"; o=$(S "$@"); rc=$?
  if [ "$rc" != 0 ] && [ "$(sql "SELECT count(*) FROM schedules")|$(sql "SELECT count(*) FROM schedule_overrides")|$(sql "SELECT count(*) FROM schedule_extensions")|$(inet Hine)" = "$before" ]; then
    n=$((n+1)); else bad "not refused, or it changed something: $what (rc $rc): $o"; fi
done <<'REFUSE'
a date without its zeros|holiday 2026-1-5 2026-01-09
a holiday name with a quote|holiday 2026-12-20 2026-12-24 "Tim's break"
a late holiday with no minutes|holiday late 2026-12-20 2026-12-24 lots
a day 7|set Hine 7 21:00 07:00
25 o'clock|set Hine every 25:00 07:00
a category a bedtime cannot switch off|set Hine every 21:00 07:00 porn
a child who is not there|set Nobody every 21:00 07:00
an extension of thirteen hours|extend Hine 780
an extension in words|extend Hine lots
REFUSE
[ "$n" = "$k" ] && ok "all $k refused, and not one of them changed a bedtime, a holiday, an extension or Hine's block"

echo "== 8. OUT OF TIME AT BEDTIME MUST NOT GET THE NIGHT =="
# A child already cut for running out of time when bedtime opens is not
# re-blocked (the row is already blocked), and the worker records the window
# as asserted. Until 2026-10-21 the release step then took ANY later unblock
# that the worker had not done itself for a parent's "on": the meter's
# midnight lift (set_by='new-day'), or a quiz passed during bedtime
# ('earned-back'). Either one, and the child was online until morning.
G(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent GW_CONTAINER=genkan-test-no-such-container ADGUARD_PASS="" \
       bash "$R/bin/genkan" "$@" 2>&1; }
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Aroha',10,'child','young'),('Nikau',10,'child','young'),('Ruby',10,'child','young')" >/dev/null
for k in Aroha Nikau Ruby; do
  G time "$k" >/dev/null; G spend "$k" "$(sql "SELECT remaining_min FROM time_remaining r JOIN children c ON c.id=r.child_id WHERE c.name='$k'")" >/dev/null
done
[ "$(inet Aroha)|$(inet Nikau)|$(inet Ruby)" = "true/out-of-time|true/out-of-time|true/out-of-time" ] \
  && ok "three children out of time before bedtime" || bad "out of time: $(inet Aroha) $(inet Nikau) $(inet Ruby)"
for k in Aroha Nikau Ruby; do S set "$k" every "$FROM" "$TO" >/dev/null; done
[ "$(inet Aroha)" = "true/out-of-time" ] && ok "bedtime opens: still off, as out-of-time" || bad "at bedtime: $(inet Aroha)"
# Midnight, exactly as genkan-meter lifts it when the new day's minutes arrive.
sql "UPDATE category_state cs SET blocked=false, since=now(), set_by='new-day' FROM children c
      WHERE c.id=cs.child_id AND c.name='Aroha' AND cs.category='internet'" >/dev/null
S apply >/dev/null
[ "$(inet Aroha)" = "true/bedtime" ] && ok "the meter's midnight lift is not a parent's release: Aroha is put to bed on the next run" \
  || bad "AROHA GETS THE NIGHT: after the midnight lift and a run she is $(inet Aroha)"
# A quiz passed in bed, or a chore approved: minutes, through the real genkan.
G bonus Nikau 20 "a quiz at bedtime" >/dev/null
[ "$(inet Nikau)" = "false/earned-back" ] || bad "bonus did not lift out-of-time as it should: $(inet Nikau)"
S apply >/dev/null
[ "$(inet Nikau)" = "true/bedtime" ] && ok "minutes earned at bedtime lift out-of-time, and the next run puts Nikau to bed" \
  || bad "NIKAU BOUGHT THE NIGHT: after earning and a run he is $(inet Nikau)"
# And a parent's own "on" is still a release that holds.
G on Ruby >/dev/null; S apply >/dev/null
[ "$(inet Ruby)" = "false/agent" ] && ok "a parent's on during bedtime is still honoured" || bad "a parent's on was overridden: $(inet Ruby)"

echo "== 9. spend never relabels a bedtime as out-of-time =="
# genkan spend at zero used to write over whatever was on the row, so a
# bedtime became out-of-time, which earning may lift.
S tonight Ruby >/dev/null
[ "$(inet Ruby)" = "true/bedtime" ] || bad "Ruby is not back on bedtime: $(inet Ruby)"
G bonus Ruby 5 >/dev/null
o=$(G spend Ruby 5)
[ "$(inet Ruby)" = "true/bedtime" ] && grep -q "already off" <<<"$o" && ok "running out during bedtime leaves it a bedtime, and says so" \
  || bad "spend relabelled the bedtime: $(inet Ruby) ($o)"
G bonus Ruby 30 >/dev/null
[ "$(inet Ruby)" = "true/bedtime" ] && ok "so minutes given afterwards still cannot buy the night" || bad "after a bonus Ruby is $(inet Ruby)"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
