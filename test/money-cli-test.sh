#!/usr/bin/env bash
# genkan:summary=Proves genkan's time and money verbs move exactly the minutes they say, and open only what they may.
#
# bonus, penalty, spend, earn, reopen, grant, budget and unlimited are how a
# parent (or the agent acting for one, or the dashboard) gives and takes time.
# Each one is a few lines of SQL with a child's name and a number in it. This
# suite runs the real bin/genkan against a database of its own and checks the
# ledger, the history and the block rows after every verb:
#
#   1. the minutes land where they should, and the history says the same
#   2. running out blocks; earning back lifts ONLY that block, never a bedtime
#      or a parent's off
#   3. a category grant is for today and tomorrow has no trace of it
#   4. every malformed name, number and category is refused before any SQL
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, and a gateway container
# name that does not exist, so every firewall step is skipped and says so.
#
#   sudo not required. Needs docker and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_money_test_$$"
for _t in docker; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; }
trap cleanup EXIT

echo "== a database of its own =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create a test database"; exit 1; }
psql "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
ROLE=postgres
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 && ROLE=kids_agent
[ "$ROLE" = kids_agent ] && ok "genkan runs as kids_agent, with only the grants it has at home" \
  || ok "grants.sql did not apply here, so genkan runs as the superuser (a missing grant would go unseen)"
G(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE="$ROLE" GW_CONTAINER=genkan-test-no-such-container \
       ADGUARD_PASS="" bash "$R/bin/genkan" "$@" 2>&1; }

psql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Moana',10,'child','standard'),('Rangi',12,'child','standard');" >/dev/null
M=$(psql "SELECT id FROM children WHERE name='Moana'")
RG=$(psql "SELECT id FROM children WHERE name='Rangi'")
[ -n "$M" ] && ok "two invented children" || { bad "could not seed"; exit 1; }
left(){ psql "SELECT remaining_min FROM time_remaining WHERE child_id=$1"; }
bonusmin(){ psql "SELECT COALESCE(bonus_min,0) FROM time_ledger WHERE child_id=$1 AND day=CURRENT_DATE"; }
inet(){ psql "SELECT COALESCE(blocked::text,'none')||'/'||COALESCE(set_by,'') FROM category_state WHERE child_id=$1 AND category='internet'"; }

echo "== 1. minutes land where they should =="
G time Moana >/dev/null
start=$(left "$M")
[ -n "$start" ] && [ "$start" -gt 0 ] && ok "Moana starts the day with her allowance ($start min)" || bad "starting allowance '$start'"
o=$(G bonus Moana 25 "tidy room")
[ "$(left "$M")" = $((start + 25)) ] && ok "bonus 25 gives 25 more minutes" || bad "after bonus 25: $(left "$M") ($o)"
[ "$(psql "SELECT minutes||'|'||kind||'|'||reason FROM time_events WHERE child_id=$M ORDER BY id DESC LIMIT 1")" = "25|grant|tidy room" ] \
  && ok "and the history says +25, a grant, for a tidy room" || bad "history after bonus: $(psql "SELECT minutes||'|'||kind||'|'||reason FROM time_events WHERE child_id=$M ORDER BY id DESC LIMIT 1")"
o=$(G penalty Moana 10 "late to dinner")
[ "$(left "$M")" = $((start + 15)) ] && ok "penalty 10 takes 10 back" || bad "after penalty 10: $(left "$M") ($o)"
[ "$(psql "SELECT minutes FROM time_events WHERE child_id=$M AND kind='penalty'")" = -10 ] && ok "recorded as -10" || bad "penalty history"
psql "INSERT INTO tasks(name,minutes,needs_approval,active,everyone,set_by) VALUES('Feed the cat',12,true,true,true,'test')" >/dev/null
b=$(left "$M"); o=$(G earn Moana "Feed the cat")
[ "$(left "$M")" = $((b + 12)) ] && ok "earn by a job's name pays that job's 12 minutes" || bad "earn by name: $(left "$M") vs $((b + 12)) ($o)"
[ "$(psql "SELECT reason FROM time_events WHERE child_id=$M AND kind='earn' ORDER BY id DESC LIMIT 1")" = "task:Feed the cat" ] \
  && ok "and says which job" || bad "earn history: $(psql "SELECT reason FROM time_events WHERE child_id=$M AND kind='earn' ORDER BY id DESC LIMIT 1")"
[ "$(psql "SELECT count(*) FROM time_events WHERE child_id=$RG")" = 0 ] && ok "none of it touched Rangi" || bad "Rangi's history changed"

echo "== 2. running out blocks; earning back lifts only that =="
o=$(G spend Moana "$(left "$M")")
[ "$(left "$M")" = 0 ] && ok "spending what is left leaves 0" || bad "after spending: $(left "$M")"
[ "$(inet "$M")" = "true/out-of-time" ] && ok "and blocks her, marked out-of-time" || bad "after running out: $(inet "$M") ($o)"
o=$(G bonus Moana 15)
[ "$(inet "$M")" = "false/earned-back" ] && ok "a bonus while out of time lifts the out-of-time block" || bad "after bonus: $(inet "$M") ($o)"
# A bedtime is not a budget: minutes never buy it back.
psql "INSERT INTO category_state(child_id,category,blocked,set_by) VALUES($RG,'internet',true,'bedtime')
      ON CONFLICT (child_id,category) DO UPDATE SET blocked=true, set_by='bedtime'" >/dev/null
G bonus Rangi 30 >/dev/null; G earn Rangi 20 >/dev/null; G reopen Rangi >/dev/null
[ "$(inet "$RG")" = "true/bedtime" ] && ok "bonus, earn and reopen at bedtime credit minutes and leave bedtime alone" || bad "bedtime after earning: $(inet "$RG")"
psql "UPDATE category_state SET set_by='agent' WHERE child_id=$RG AND category='internet'" >/dev/null
G bonus Rangi 30 >/dev/null; G reopen Rangi >/dev/null
[ "$(inet "$RG")" = "true/agent" ] && ok "and a parent's off stays off too" || bad "a parent's block after earning: $(inet "$RG")"

echo "== 3. a category grant is for today =="
psql "INSERT INTO category_budgets(child_id,category,daily_min) VALUES($M,'gaming',60);
      INSERT INTO category_state(child_id,category,blocked,set_by) VALUES($M,'gaming',true,'over-budget');" >/dev/null
today(){ psql "SELECT today_min FROM category_budget_today WHERE child_id=$M AND category='gaming'"; }
o=$(G grant Moana gaming 30)
[ "$(today)" = 90 ] && ok "grant gaming 30 makes today's gaming 90" || bad "today's gaming after grant: $(today) ($o)"
[ "$(psql "SELECT daily_min FROM category_budgets WHERE child_id=$M AND category='gaming'")" = 60 ] \
  && ok "and leaves the standing 60 alone" || bad "the standing budget changed"
[ "$(psql "SELECT blocked FROM category_state WHERE child_id=$M AND category='gaming'")" = f ] \
  && ok "and lifts the over-budget gaming block" || bad "gaming still blocked after a grant"
psql "UPDATE category_extra SET day=CURRENT_DATE-1 WHERE child_id=$M" >/dev/null
[ "$(today)" = 60 ] && ok "the next day it is 60 again, with nothing to undo" || bad "the day after a grant: $(today)"
psql "UPDATE category_state SET blocked=true, set_by='agent' WHERE child_id=$M AND category='gaming'" >/dev/null
G grant Moana gaming 10 >/dev/null
[ "$(psql "SELECT blocked||'/'||set_by FROM category_state WHERE child_id=$M AND category='gaming'")" = "true/agent" ] \
  && ok "a grant never lifts a gaming block a parent set" || bad "a grant lifted a parent's gaming block"
G grant Moana gaming 9999 >/dev/null
[ "$(psql "SELECT minutes FROM category_extra WHERE child_id=$M AND day=CURRENT_DATE AND category='gaming'")" = 1440 ] \
  && ok "extra for one day stops at a whole day (1440)" || bad "a day's extra went to $(psql "SELECT minutes FROM category_extra WHERE child_id=$M AND day=CURRENT_DATE")"
o=$(G budget Moana video 45)
[ "$(psql "SELECT daily_min FROM category_budgets WHERE child_id=$M AND category='video'")" = 45 ] && ok "budget video 45 sets the standing limit" || bad "budget: $o"
o=$(G budget Moana video none)
[ "$(psql "SELECT count(*) FROM category_budgets WHERE child_id=$M AND category='video'")" = 0 ] && ok "budget video none removes it" || bad "budget none: $o"
o=$(G budget Moana video 1441)
[ "$(psql "SELECT count(*) FROM category_budgets WHERE child_id=$M AND category='video'")" = 0 ] && ok "a budget of 1441 minutes is refused" || bad "budget 1441 was saved ($o)"
o=$(G unlimited Rangi)
[ "$(psql "SELECT budget_min FROM time_ledger WHERE child_id=$RG AND day=CURRENT_DATE")" = 999 ] && ok "unlimited marks today as no limit" || bad "unlimited: $o"
[ "$(inet "$RG")" = "true/agent" ] && ok "and still does not lift a parent's off" || bad "unlimited lifted a parent's block: $(inet "$RG")"
G time Rangi | grep -q "no limit today" && ok "time says 'no limit today', not the teen tier" || bad "time after unlimited: $(G time Rangi)"

echo "== 4. malformed input is refused before any SQL =="
before=$(psql "SELECT count(*)||'/'||COALESCE(sum(minutes),0) FROM time_events")
tables=$(psql "SELECT count(*) FROM pg_tables WHERE schemaname='public'")
for args in "bonus Moana 10000" "bonus Moana -5" "bonus Moana 1e3" "bonus Moana;DROP 5" "bonus Moana 5 it's" \
            "penalty Moana 5 x'y" "spend Moana 99999" "earn Moana a'b" "grant Moana internet 30" \
            "grant Moana gaming -5" "bonus Nobody 5" "budget Moana gaming lots"; do
  # shellcheck disable=SC2086
  G $args >/dev/null
done
[ "$(psql "SELECT count(*)||'/'||COALESCE(sum(minutes),0) FROM time_events")" = "$before" ] \
  && ok "twelve malformed commands moved no minutes and wrote no history" || bad "a malformed command wrote: $before -> $(psql "SELECT count(*)||'/'||COALESCE(sum(minutes),0) FROM time_events")"
[ "$(psql "SELECT count(*) FROM children WHERE name IN ('Moana','Rangi')")" = 2 ] \
  && [ "$(psql "SELECT count(*) FROM pg_tables WHERE schemaname='public'")" = "$tables" ] \
  && ok "and no table or child went missing" || bad "something was dropped"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
