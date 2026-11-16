#!/usr/bin/env bash
# genkan:summary=Proves the Trends page judges each day against that day's budget, not today's.
#
# `genkan grant` and `genkan unlimited` write extra minutes against ONE day
# (category_extra), so today's cap can be a whole day while yesterday's was an
# hour. The Trends page counted the days a child ran over a budget against
# today's cap, so one "unlimited today" made every day in the window look
# inside budget. Each day now carries its own caps (dashboard/analytics.mjs).
#
# IT NEVER TOUCHES THE HOUSEHOLD. Its own database, one made-up child, and the
# real analytics() and trends() read it through a throwaway kids_app login.
#
#   sudo not required. Needs docker, node and a running postgres container
#   publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_analytics_test_$$"
ROLE="genkan_analytics_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
for _t in docker node; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac

pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
cleanup(){
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
}
trap cleanup EXIT

echo "== a throwaway database =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null \
  || { echo "could not create $ROLE"; exit 1; }
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -qtAc "$1" </dev/null; }

# Kauri: an hour of gaming a day. 90 minutes three days ago (over), 30 two
# days ago, and today a parent pressed "unlimited today" and Kauri played 100.
sql "INSERT INTO children(name,kind,policy_tier,active) VALUES('Kauri','child','standard',true);
     INSERT INTO category_budgets(child_id,category,daily_min) SELECT id,'gaming',60 FROM children WHERE name='Kauri';
     INSERT INTO category_usage(child_id,day,category,used_min) SELECT id,CURRENT_DATE-3,'gaming',90 FROM children WHERE name='Kauri';
     INSERT INTO category_usage(child_id,day,category,used_min) SELECT id,CURRENT_DATE-2,'gaming',30 FROM children WHERE name='Kauri';
     INSERT INTO category_usage(child_id,day,category,used_min) SELECT id,CURRENT_DATE,'gaming',100 FROM children WHERE name='Kauri';
     INSERT INTO category_extra(child_id,day,category,minutes) SELECT id,CURRENT_DATE,'gaming',1440 FROM children WHERE name='Kauri';" \
  && ok "seeded one made-up child with an unlimited day today" || { bad "seeding failed"; exit 1; }

run(){ # prints: <today's gaming budget>|<cap three days ago>|<cap today>|<the budget pill>
  ( cd "$R/dashboard" && KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" node --input-type=module -e '
    import pg from "pg";
    import { analytics } from "./analytics.mjs";
    import { trends } from "./views.mjs";
    const pool = new pg.Pool({ connectionString: process.env.KIDS_DB_URL });
    const q = async (t, p) => (await pool.query(t, p)).rows;
    const a = await analytics(q, 7);
    const k = a.kids.find(x => x.name === "Kauri");
    const n = k.days.length;
    const pill = (trends({}, a).match(/(Inside every budget|Over a budget on [^<]*)/) || ["no pill"])[0];
    console.log([k.budgets.gaming, k.days[n - 4].caps?.gaming, k.days[n - 1].caps?.gaming, pill].join("|"));
    await pool.end();' 2>&1 )
}

echo "== 1. a past day is judged against its own budget =="
r=$(run)
IFS='|' read -r today past capnow pill <<<"$r"
[ "$today" = 1500 ] && ok "today's meter still shows today's cap (60 + 1440)" || bad "today's gaming budget: '$today' ($r)"
[ "$past" = 60 ] && ok "three days ago the cap was the standing hour" || bad "cap three days ago: '$past' ($r)"
[ "$capnow" = 1500 ] && ok "today's cap carries today's extra" || bad "cap today: '$capnow' ($r)"
[ "$pill" = "Over a budget on 1 of 7 days" ] && ok "the 90-minute day counts as over, though today is unlimited" \
  || bad "Trends says '$pill' ($r)"

echo "== 2. an extra granted on a past day belongs to that day =="
sql "INSERT INTO category_extra(child_id,day,category,minutes) SELECT id,CURRENT_DATE-3,'gaming',40 FROM children WHERE name='Kauri';"
r=$(run)
IFS='|' read -r today past capnow pill <<<"$r"
[ "$past" = 100 ] && ok "that day's cap is 60 + 40" || bad "cap three days ago: '$past' ($r)"
[ "$pill" = "Inside every budget" ] && ok "so its 90 minutes were inside budget" || bad "Trends says '$pill' ($r)"

echo "== 3. the Week page counts each chore once =="
# Last week: a chore approved on the dashboard writes a claim AND a task event;
# a chore credited with genkan earn writes only the event (by agent). The page
# used to count every task event, or hide the earn line when a claim existed.
sql "INSERT INTO tasks(name,minutes) VALUES ('Dishes',30) ON CONFLICT DO NOTHING;
     INSERT INTO earn_claims(child_id,task_id,status,decided_by,decided_ts)
       SELECT c.id, t.id, 'approved', 'dashboard', date_trunc('week', now() - interval '7 days') + interval '1 day 19 hours'
         FROM children c, tasks t WHERE c.name='Kauri' AND t.name='Dishes';
     INSERT INTO time_events(ts,child_id,minutes,kind,reason,by)
       SELECT date_trunc('week', now() - interval '7 days') + interval '1 day 19 hours', id, 30, 'earn', 'task:Dishes', 'dashboard' FROM children WHERE name='Kauri';
     INSERT INTO time_events(ts,child_id,minutes,kind,reason,by)
       SELECT date_trunc('week', now() - interval '7 days') + interval '3 days 10 hours', id, 20, 'earn', 'task:Mow the lawn', 'agent' FROM children WHERE name='Kauri';"
r=$( cd "$R/dashboard" && KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" node --input-type=module -e '
    import pg from "pg";
    import { digest } from "./analytics.mjs";
    const pool = new pg.Pool({ connectionString: process.env.KIDS_DB_URL });
    const q = async (t, p) => (await pool.query(t, p)).rows;
    const ref = (await q("SELECT (now() - interval '"'"'7 days'"'"')::date::text AS d"))[0].d;
    const k = (await digest(q, ref)).kids.find(x => x.name === "Kauri");
    console.log([k.chores.length, k.taskCount, k.taskMin].join("|"));
    await pool.end();' 2>&1 )
[ "$r" = "1|1|20" ] && ok "one chore approved, and one credited by a parent for 20 minutes, not two of each" || bad "Week page chores: '$r' (approved|credited|credited minutes)"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
