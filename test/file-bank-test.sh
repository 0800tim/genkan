#!/usr/bin/env bash
# genkan:summary=A file bank's numbers and links are not trusted: markup for a pass mark is not served, a javascript: link is not a link.
#
# A database bank has int columns and a package passed tools/validate-package.mjs,
# but a file bank in portal/quizzes is whatever is in the folder: `genkan-quiz
# install` checks the bank rules, a hand copy or a pulled change checks nothing.
# Until 2026-10-21 three of its fields reached a page as they came:
#
#   1. pass_mark and minutes_per_pass on the child's study, quiz and result
#      pages. A bank whose round numbers are not positive whole numbers (the
#      validator's own rule) is now not served at all, and the log says why.
#   2. suggested_age_min on the parent's Learn to earn page. Now a whole
#      number from 3 to 19 or nothing.
#   3. a read_first link's address on the study page: escaped, so no markup,
#      but a javascript: address was still a working link. Now only https://
#      is a link; anything else is its label alone.
#
# And the shipped banks must all still be served, or the fix took the shelf
# with it.
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database and its own bank folder,
# the portal and dashboard in demo mode on loopback ports, as a kids_app login.
#
#   sudo not required. Needs docker, node, curl, python3 and a running postgres
#   container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_filebank_test_$$"
ROLE="genkan_filebank_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
DP=$(( 24000 + $$ % 8000 )); PP=$(( DP + 1 ))
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d); PIDS=()
cleanup(){
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a bank folder of its own: every shipped bank, and two that are not to be trusted =="
QD="$WORK/quizzes"; mkdir -p "$QD"; cp "$R"/portal/quizzes/*.json "$QD/"
SHIPPED=$(ls "$QD"/*.json | wc -l)
python3 - "$R/portal/quizzes/astronomy.json" "$QD" <<'PY'
import json, sys
src, qd = sys.argv[1], sys.argv[2]
p = "<x-filebank-probe><img src=x onerror=alert(1)>"
d = json.load(open(src)); d.update(id="bad-numbers", title="Bad numbers", pass_mark=p, minutes_per_pass=p, suggested_age_min=p)
json.dump(d, open(f"{qd}/bad-numbers.json", "w"))
d = json.load(open(src)); d.update(id="odd-links", title="Odd links")
d["read_first"] = {"title": "Before you start", "body": ["Have a look at these."],
                   "links": [{"label": "A script, not a page", "url": "javascript:alert(document.cookie)"},
                             {"label": "Also not a page", "url": " JaVaScRiPt:alert(1)"},
                             {"label": "A data address", "url": "data:text/html,<b>x</b>"},
                             {"label": "A real page", "url": "https://en.wikipedia.org/wiki/Moon"}]}
json.dump(d, open(f"{qd}/odd-links.json", "w"))
PY
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -n 5; echo "schema load failed"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Moana',11,'child','young')" >/dev/null
URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB"
KIDS_DB_URL="$URL" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$DP DASH_TOKEN=genkan-demo QUIZ_DIR="$QD" \
  GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" PACK_SHELF="$WORK/no-shelf" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
KIDS_DB_URL="$URL" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$PP QUIZ_DIR="$QD" \
  node "$R/dashboard/portal.mjs" >"$WORK/portal.log" 2>&1 & PIDS+=($!)
for p in $DP $PP; do for _ in $(seq 1 60); do curl -s -o /dev/null "http://127.0.0.1:$p/" && break; sleep 0.2; done; done
curl -s -o /dev/null "http://127.0.0.1:$PP/" && curl -s -o /dev/null "http://127.0.0.1:$DP/" \
  && ok "dashboard and portal answering, on $SHIPPED shipped banks and two more" || { bad "servers did not start"; tail -n 5 "$WORK"/*.log; exit 1; }
# In demo mode the portal is told which child is asking; at home it knows.
get(){ curl -s -o "$WORK/page" -w '%{http_code}' "http://127.0.0.1:$PP$1?kid=Moana"; }

echo "== 1. a pass mark that is markup is not served =="
grep -q "bad-numbers.json: skipped (its round numbers" "$WORK/portal.log" && ok "the portal skips the bank, and its log says why" \
  || bad "no skip line: $(grep -m3 'bad-numbers\|file banks' "$WORK/portal.log")"
code=$(get /study/astronomy)
[ "$code" = 200 ] && grep -q "Astronomy" "$WORK/page" && ok "a good bank's study page answers, so the next checks mean something" || bad "astronomy's study page: $code"
for pg in /study/bad-numbers /quiz/bad-numbers /; do
  code=$(get "$pg")
  if grep -q "x-filebank-probe" "$WORK/page"; then bad "$pg: THE MARKUP IS LIVE"
  elif grep -q "Bad numbers" "$WORK/page"; then bad "$pg ($code) still shows the bank"
  else ok "$pg ($code): the bank and its markup are nowhere"; fi
done
served=$(grep -oE 'portal: [0-9]+ file banks' "$WORK/portal.log" | tail -1 | grep -oE '[0-9]+')
[ "$served" = $((SHIPPED + 1)) ] && ok "every one of the $SHIPPED shipped banks is still served, and the odd-links one" \
  || bad "the portal serves $served file banks, not $((SHIPPED + 1)): $(grep 'skipped' "$WORK/portal.log" | head -5)"

echo "== 2. the dashboard shows a file bank's age only as a number =="
curl -s "http://127.0.0.1:$DP/earn" -o "$WORK/earn"
grep -q "Bad numbers" "$WORK/earn" || bad "the bad bank is not on the Learn to earn page at all, so this proves nothing"
grep -q "<x-filebank-probe>\|<img src=x" "$WORK/earn" && bad "a file bank's age is live markup on the dashboard: $(grep -o '.\{40\}<x-filebank-probe>' "$WORK/earn" | head -1)" \
  || ok "the bank is listed, and its age is not markup"

echo "== 3. a read-first link must be https to be a link =="
code=$(get /study/odd-links)
[ "$code" = 200 ] && grep -q "A script, not a page" "$WORK/page" || bad "the odd-links study page: $code"
grep -qi 'href="[[:space:]]*javascript:\|href="data:' "$WORK/page" && bad "a javascript: or data: address is a link on the study page: $(grep -oi 'href="[^"]*"' "$WORK/page" | grep -i 'javascript\|data:' | head -2)" \
  || ok "javascript: (in any case, with a leading space) and data: are shown as their labels, not links"
grep -q 'href="https://en.wikipedia.org/wiki/Moon"' "$WORK/page" && ok "and the https one is still a link" || bad "the https link went too"

grep -q "permission denied" "$WORK/dash.log" "$WORK/portal.log" && bad "kids_app was refused something: $(grep -h -m2 'permission denied' "$WORK"/*.log)" \
  || ok "all of it as kids_app, with nothing refused"
echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
