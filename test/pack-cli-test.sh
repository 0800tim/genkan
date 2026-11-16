#!/usr/bin/env bash
# genkan:summary=genkan-pack's list, re-install, --force, --off and refusals, and a hostile shelf file that must run nothing.
#
# test/package-test.sh proves the validator and one install and remove. This
# covers the rest of bin/genkan-pack, all of it run as kids_agent with the
# grants it has at home:
#
#   1. list, with nothing installed and with something installed
#   2. A SHELF FILE IS A STRANGER'S TEXT. portal/quizzes/community/ is where
#      contributed packages land, and `list` reads every file there. Until
#      2026-10-21 it put each file's "id" into SQL unchecked, so a file whose
#      id carried a quote and a statement ran it as kids_agent when a parent
#      typed `genkan-pack list`. The one planted here would have granted every
#      child 999 minutes. A title carrying a terminal escape is shown inert.
#   3. installing again needs --force; --force replaces every question
#   4. a package with a file bank's id is refused (the file would hide it)
#   5. remove --off takes it off the kids' list and keeps it; remove deletes it
#   6. flags and file names it does not know are refused before anything runs
#   7. the dashboard's shelf list shows a hostile file as text (its age was
#      shown raw until 2026-10-21)
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, a shelf and a bank folder
# in a temporary directory.
#
#   sudo not required. Needs docker, node, python3 and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_packcli_test_$$"
ROLE="genkan_packcli_test_$$"
for _t in docker node python3 curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a database of its own, a shelf and a bank folder of its own =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -n 5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 \
  || { echo "grants.sql did not apply, so kids_agent cannot be tested"; exit 1; }
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Kahu',10,'child','standard'),('Mere',12,'child','standard')" >/dev/null
SHELF="$WORK/shelf"; QD="$WORK/quizzes"; mkdir -p "$SHELF" "$QD"
EX="$R/portal/quizzes/community/paint-and-colour.json"
cp "$EX" "$SHELF/"
# A file bank called astronomy, as the portal's folder would have.
cp "$R/portal/quizzes/astronomy.json" "$QD/"
P(){ GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent PG_CONTAINER="$PG" GENKAN_REPO="$R" QUIZ_DIR="$QD" PACK_SHELF="$SHELF" \
       bash "$R/bin/genkan-pack" "$@" 2>&1; }
ok "kids_agent, with the grants it has at home"

echo "== 1. list =="
o=$(P list); rc=$?
[ "$rc" = 0 ] && grep -q "nothing installed yet" <<<"$o" && grep -E "paint-and-colour .*not installed" <<<"$o" >/dev/null \
  && ok "nothing installed, and the shelf's package shown as not installed" || bad "list on an empty box (rc $rc): $o"
o=$(P install "$SHELF/paint-and-colour.json"); rc=$?
[ "$rc" = 0 ] && [ "$(sql "SELECT questions||'|'||live FROM quiz_package_summary WHERE bank_id='paint-and-colour'")" = "40|true" ] \
  && ok "install as kids_agent: 40 questions, live" || bad "install as kids_agent (rc $rc): $o"
o=$(P list)
author=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["package"]["author"][:20])' "$EX")
grep -E "^  paint-and-colour +$author" <<<"$o" >/dev/null && grep -q " live " <<<"$o" && grep -E "paint-and-colour .* installed$" <<<"$o" >/dev/null \
  && ok "list shows it installed, with its author, live, and the shelf copy as installed" || bad "list after install: $o"

echo "== 2. a hostile shelf file runs nothing =="
# Built so the file passes nothing and needs nothing: list reads it raw.
python3 - "$SHELF/evil.json" <<'PY'
import json, sys
evil = "x'; INSERT INTO time_events(child_id,minutes,kind,reason,by) SELECT id,999,'grant','from-the-shelf','shelf' FROM children; SELECT '"
json.dump({"id": evil, "title": "Nice \x1b]0;pwned\x07\x1b[2J title", "package": {"author": "a\x1b[31mstranger"}}, open(sys.argv[1], "w"))
PY
o=$(P list); rc=$?
n=$(sql "SELECT count(*) FROM time_events WHERE reason='from-the-shelf'")
[ "$n" = 0 ] && ok "a shelf file whose id is a SQL statement ran nothing (no 999 minutes for anyone)" \
  || bad "THE SHELF FILE RAN SQL: $n time_events rows granting 999 minutes"
grep -q "not a valid package id" <<<"$o" && ok "and list says that file's id is not valid" || bad "list did not flag the bad id: $o"
grep -q $'\x1b' <<<"$o" && bad "a terminal escape from a shelf file reached the terminal" || ok "no terminal escape from its title or author reached the output"
o=$(P install "$SHELF/evil.json"); rc=$?
[ "$rc" != 0 ] && [ "$(sql "SELECT count(*) FROM time_events")" = 0 ] && ok "and installing it is refused too" || bad "install of the hostile file (rc $rc): $o"
rm -f "$SHELF/evil.json"

echo "== 3. again needs --force, and --force replaces =="
o=$(P install "$SHELF/paint-and-colour.json"); rc=$?
[ "$rc" = 1 ] && grep -q "already installed" <<<"$o" && grep -q -- "--force" <<<"$o" \
  && ok "installing again is refused, and says --force" || bad "re-install without --force (rc $rc): $o"
python3 - "$EX" "$WORK/paint-and-colour.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["questions"][0]["prompt"] = "Which two colours make green, in this updated edition?"
json.dump(d, open(sys.argv[2], "w"))
PY
o=$(P install "$WORK/paint-and-colour.json" --force); rc=$?
[ "$rc" = 0 ] && [ "$(sql "SELECT count(*) FROM quiz_bank_questions WHERE bank_id='paint-and-colour' AND prompt LIKE '%updated edition%'")" = 1 ] \
  && [ "$(sql "SELECT count(*) FROM quiz_bank_questions WHERE bank_id='paint-and-colour'")" = 40 ] \
  && ok "--force installs the new edition: the changed question is there, still 40" || bad "--force (rc $rc): $o"

echo "== 4. a file bank's id is refused =="
python3 - "$EX" "$WORK/astronomy.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["id"] = "astronomy"
json.dump(d, open(sys.argv[2], "w"))
PY
o=$(P install "$WORK/astronomy.json"); rc=$?
[ "$rc" = 1 ] && grep -q "file bank beats a" <<<"$o" && [ "$(sql "SELECT count(*) FROM quiz_banks WHERE id='astronomy'")" = 0 ] \
  && ok "a package called astronomy, beside a file bank called astronomy, is refused and nothing stored" || bad "file bank clash (rc $rc): $o"

echo "== 5. --off, then remove =="
o=$(P remove paint-and-colour --off); rc=$?
[ "$rc" = 0 ] && [ "$(sql "SELECT live||'|'||questions FROM quiz_package_summary WHERE bank_id='paint-and-colour'")" = "false|40" ] \
  && ok "--off takes it off the kids' list and keeps its 40 questions" || bad "--off (rc $rc): $o / $(sql "SELECT live, questions FROM quiz_package_summary WHERE bank_id='paint-and-colour'")"
grep -q " off " <<<"$(P list)" && ok "and list shows it off" || bad "list after --off: $(P list | head -4)"
o=$(P remove paint-and-colour); rc=$?
[ "$rc" = 0 ] && [ "$(sql "SELECT count(*) FROM quiz_banks WHERE id='paint-and-colour'")|$(sql "SELECT count(*) FROM quiz_packages")" = "0|0" ] \
  && ok "remove deletes it" || bad "remove (rc $rc): $o"
o=$(P remove paint-and-colour); rc=$?
[ "$rc" = 1 ] && grep -q "nothing removed" <<<"$o" && ok "removing it again says nothing was removed" || bad "second remove (rc $rc): $o"

echo "== 6. what it does not know, it refuses before running anything =="
n=0
for args in "install $SHELF/paint-and-colour.json --frce" "remove paint-and-colour --of" "remove Bad_Id" \
            "install $WORK/not-there.json" "frobnicate"; do
  o=$(P $args); rc=$?; [ "$rc" = 1 ] && n=$((n+1)) || bad "not refused: genkan-pack $args (rc $rc)"
done
cp "$EX" "$WORK/paint.txt"; o=$(P install "$WORK/paint.txt"); rc=$?
[ "$rc" = 1 ] && grep -q "named <id>.json" <<<"$o" && n=$((n+1)) || bad "a file not named .json: rc $rc"
[ "$n" = 6 ] && [ "$(sql "SELECT count(*) FROM quiz_packages")" = 0 ] \
  && ok "a misspelt flag on install and on remove, a bad id, a missing file, an unknown command and a .txt: all refused, nothing installed"

echo "== 7. the dashboard shows a hostile shelf file as text =="
# The Learn to earn page lists the shelf too (dashboard/earn.mjs, refreshShelf).
# Every string there was escaped, but suggested_age_min was shown raw.
python3 - "$SHELF/markup.json" <<'PY'
import json, sys
p = "<x-genkan-shelf-probe>"
json.dump({"id": "markup-pack", "title": "Shelf " + p, "suggested_age_min": p + "<img src=x onerror=alert(1)>",
           "questions": [], "package": {"author": p, "licence": p, "description": p, "tags": [p]}}, open(sys.argv[1], "w"))
PY
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"; DP=$(( 24000 + $$ % 8000 ))
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$DP DASH_TOKEN=genkan-demo \
  QUIZ_DIR="$QD" PACK_SHELF="$SHELF" GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & DPID=$!
for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$DP/" && break; sleep 0.2; done
curl -s "http://127.0.0.1:$DP/earn" -o "$WORK/earn"
kill "$DPID" 2>/dev/null; wait "$DPID" 2>/dev/null
if ! grep -q "markup-pack\|Shelf &lt;x-genkan-shelf-probe&gt;" "$WORK/earn"; then bad "the shelf file is not on the page at all, so this proves nothing: $(head -c 200 "$WORK/earn")"
elif grep -q "<x-genkan-shelf-probe>\|<img src=x" "$WORK/earn"; then bad "a shelf file's markup is live on the dashboard: $(grep -o '.\{60\}<x-genkan-shelf-probe>.\{20\}' "$WORK/earn" | head -2)"
else ok "the shelf file is listed, and its title, author, licence, description, tags and age are all text"; fi

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
