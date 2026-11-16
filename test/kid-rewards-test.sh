#!/usr/bin/env bash
# genkan:summary=Proves the child page's suggested category grant says exactly what genkan grant will then do.
#
# The child page (dashboard/kid-insights.mjs rewards) offers "N more minutes of
# gaming today" with the command and a sentence saying what it will do:
# "Raises today's gaming cap from X to Y". Until 2026-10-20 X was the standing
# budget from category_budgets, so after a grant earlier in the day it named a
# cap the child no longer had, and Y was too low by the same amount. A parent
# reads that sentence before pressing the button, so it has to be true.
#
# This suite builds the page's numbers as the dashboard does (kids_app, the
# real kidInsights), then runs the suggested command with the real bin/genkan
# and checks the cap the meter will enforce (category_budget_today) against
# both ends of the sentence:
#
#   1. with no grant today, from the standing budget to budget + N
#   2. after a grant today, from the cap as it now stands, not the standing one
#   3. once today is unlimited, the grant is not offered at all
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, and a gateway container
# name that does not exist, so every firewall step is skipped.
#
#   sudo not required. Needs docker, node and a running postgres container
#   publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_rewards_test_$$"
ROLE="genkan_rewards_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
for _t in docker node; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }
cleanup(){
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
}
trap cleanup EXIT

echo "== a database of its own, one invented child who passed five rounds =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create a test database"; exit 1; }
psql "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
GROLE=postgres
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 && GROLE=kids_agent
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $ROLE"; exit 1; }
G(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE="$GROLE" GW_CONTAINER=genkan-test-no-such-container \
       ADGUARD_PASS="" bash "$R/bin/genkan" "$@" 2>&1; }

psql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Tui',11,'child','standard');" >/dev/null
T=$(psql "SELECT id FROM children WHERE name='Tui'")
psql "INSERT INTO category_budgets(child_id,category,daily_min) VALUES($T,'gaming',60);
      INSERT INTO quiz_rounds(ts,child_id,bank_id,asked,correct,passed,minutes)
        SELECT now() - make_interval(days => d), $T, 'astronomy', 10, 9, true, 10 FROM generate_series(1,5) d;" >/dev/null
[ -n "$T" ] && [ "$(psql "SELECT count(*) FROM quiz_rounds WHERE child_id=$T AND passed")" = 5 ] \
  && ok "Tui: 60 minutes of gaming a day, five passed rounds this week" || { bad "could not seed"; exit 1; }

# The suggestion as the dashboard builds it: kids_app, the real kidInsights.
# Prints the command and the effect on two lines, or NONE.
suggest(){ ( cd "$R/dashboard" && KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" node --input-type=module -e '
  import pg from "pg";
  import { kidInsights } from "./kid-insights.mjs";
  const pool = new pg.Pool({ connectionString: process.env.KIDS_DB_URL });
  const q = (t, p) => pool.query(t, p).then(r => r.rows);
  const [child] = await q("SELECT id, name, age, policy_tier FROM children WHERE id=$1", ['"$T"']);
  const ins = await kidInsights(q, child);
  const s = ins.rewards.find(r => r.id === "cat");
  console.log(s ? `${s.command}\n${s.effect}` : "NONE");
  await pool.end();' ) 2>&1; }
capnow(){ psql "SELECT today_min FROM category_budget_today WHERE child_id=$T AND category='gaming'"; }
fmtmin(){ ( cd "$R/dashboard" && node --input-type=module -e "import { fmt } from './analytics.mjs'; console.log(fmt.min($1))" ); }

# Reads "from X to Y" out of the effect, checks X against the cap right now,
# runs the suggested command, and checks Y against the cap afterwards.
check(){ local label="$1" s cmd eff from to before after
  s=$(suggest); cmd=$(sed -n 1p <<<"$s"); eff=$(sed -n 2p <<<"$s")
  case "$cmd" in "genkan grant Tui gaming "*) ;; *) bad "$label: no gaming grant suggested ($s)"; return;; esac
  from=$(sed -n "s/.*cap from \(.*\) to \(.*\), and clears.*/\1/p" <<<"$eff" | sed 's/ (it already.*//')
  to=$(sed -n "s/.*cap from .* to \([^,(]*\)[,(].*/\1/p" <<<"$eff" | sed 's/ $//')
  before=$(fmtmin "$(capnow)")
  [ "$from" = "$before" ] && ok "$label: it says from $from, and today's cap is $before" \
    || bad "$label: it says from '$from' but today's cap is $before ($eff)"
  G ${cmd#genkan } >/dev/null
  after=$(fmtmin "$(capnow)")
  [ "$to" = "$after" ] && ok "$label: it says to $to, and after the command the cap is $after" \
    || bad "$label: it says to '$to' but after the command the cap is $after ($eff)"
}

echo "== 1. no grant yet today =="
check "no grant today"

echo "== 2. after a grant earlier today =="
check "after a grant"
grep -q "already includes" <<<"$(suggest)" && ok "and it says some of today's cap was granted today" \
  || bad "the sentence does not mention today's grant: $(suggest)"

echo "== 3. once today is unlimited =="
G unlimited Tui >/dev/null
[ "$(psql "SELECT extra_min FROM category_budget_today WHERE child_id=$T AND category='gaming'")" = 1440 ] \
  && ok "genkan unlimited gives a whole day's extra" || bad "unlimited did not write 1440"
[ "$(suggest)" = NONE ] && ok "and no more gaming is suggested, because there is none left to give" \
  || bad "still suggested after unlimited: $(suggest)"

echo
echo "kid-rewards-test: $pass passed, $fail failed"
[ "$fail" = 0 ]
