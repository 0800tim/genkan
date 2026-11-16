#!/usr/bin/env bash
# genkan:summary=Every dashboard and portal page, read the way a screen reader and a keyboard meet it.
#
# Runs tools/a11y-check.py over every page of a throwaway dashboard and portal
# serving the demo household: a lang, a viewport, a title, one <h1> and no
# skipped heading level, a name for every form control, button, link and
# image, no duplicate ids, and nothing clickable that a keyboard cannot reach.
# A duplicate id is more than a screen-reader problem here: on the Devices page
# it once made Assign read the wrong row's owner (fixed 2026-10-17).
#
# It cannot judge colour contrast or focus order; those need the pages
# rendered, and the screenshot pass in docs/OPERATIONS.md covers them.
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, seeded with demo/seed.sql,
# and both servers in demo mode on loopback ports.
#
#   sudo not required. Needs docker, node, curl, python3 and a running
#   postgres container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_a11y_test_$$"
ROLE="genkan_a11y_test_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
DP=$(( 27000 + $$ % 9000 )); PP=$(( DP + 1 ))
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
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

echo "== the demo household in a database of its own =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "ALTER DATABASE $DB SET timezone='Pacific/Auckland';" >/dev/null 2>&1 </dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
for f in seed seed-learn; do
  docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/demo/$f.sql" >/dev/null 2>&1 || { bad "demo/$f.sql did not load"; exit 1; }
done
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;" >/dev/null 2>&1 </dev/null
URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB"
KIDS_DB_URL="$URL" GENKAN_DEMO=1 GENKAN_DB="$DB" BIND=127.0.0.1 PORT=$DP KIDNET=/bin/false \
  GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" QUIZ_DIR="$R/portal/quizzes" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
KIDS_DB_URL="$URL" GENKAN_DEMO=1 BIND=127.0.0.1 PORT=$PP QUIZ_DIR="$R/portal/quizzes" \
  node "$R/dashboard/portal.mjs" >"$WORK/portal.log" 2>&1 & PIDS+=($!)
for p in $DP $PP; do for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$p/" && break; sleep 0.2; done; done
KID=$(docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "SELECT name FROM children WHERE kind='child' ORDER BY id LIMIT 1" </dev/null)
BANK=$(ls "$R"/portal/quizzes/*.json | head -1 | xargs basename | sed 's/\.json$//')
[ -n "$KID" ] && ok "dashboard on :$DP and portal on :$PP, demo child $KID" || { bad "the demo household did not load"; exit 1; }

echo "== the parent's dashboard =="
o=$(python3 -I "$R/tools/a11y-check.py" "http://127.0.0.1:$DP" / /live /week /trends "/trends?days=30" /analytics /earn \
      /devices /family /settings /notify /system "/kid/$(printf '%s' "$KID" | tr 'A-Z' 'a-z')" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "every dashboard page passes ($(grep -c '^  ok' <<<"$o") pages)" || bad "dashboard pages:"$'\n'"$(grep -v '^  ok' <<<"$o")"

echo "== the children's portal =="
o=$(python3 -I "$R/tools/a11y-check.py" "http://127.0.0.1:$PP" "/?kid=$KID" "/me?kid=$KID" "/learn?kid=$KID" "/hub?kid=$KID" \
      "/badges?kid=$KID" "/study/$BANK?kid=$KID" "/quiz/$BANK?kid=$KID" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "every portal page passes ($(grep -c '^  ok' <<<"$o") pages)" || bad "portal pages:"$'\n'"$(grep -v '^  ok' <<<"$o")"
q=$(curl -s "http://127.0.0.1:$PP/quiz/$BANK?kid=$KID")
grep -q 'role="radiogroup" aria-labelledby="qp0"' <<<"$q" && grep -q 'id="qp0"' <<<"$q" \
  && ok "each quiz question is a radio group named by its question" || bad "quiz questions are not labelled radio groups"

echo "== the children's portal, for young readers (tools/portal-a11y.py) =="
# Contrast composited through every translucent card and every opacity down to
# the purple gradient, at both ends of it; and every control a child taps at
# least 44px tall. Each demo child, because what is on the page differs: one is
# out of time (the blocked page), one has a full clock. A quiz result exists
# only after a POST, so it is saved first and read from a file.
KIDS=$(docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "SELECT string_agg(name, ' ') FROM children WHERE kind='child' AND active" </dev/null)
PAGES=()
for k in $KIDS; do PAGES+=("/?kid=$k" "/me?kid=$k" "/learn?kid=$k" "/badges?kid=$k"); done
PAGES+=("/signin" "/study/$BANK?kid=$KID" "/quiz/$BANK?kid=$KID")
python3 - "http://127.0.0.1:$PP" "$KID" "$R/portal/quizzes" "$WORK" <<'PY' >/dev/null 2>"$WORK/result.err"
import html, json, re, sys, urllib.request, urllib.parse
P, kid, qdir, out = sys.argv[1:5]
home = urllib.request.urlopen(f"{P}/?kid={kid}").read().decode()
bank = re.search(r'class="qcard" href="/quiz/([a-z0-9-]+)', home).group(1)
s = urllib.request.urlopen(f"{P}/quiz/{bank}?kid={kid}").read().decode()
form = {"t": re.search(r'name=t value="([^"]+)"', s).group(1)}
for n, _ in re.findall(r'<p id="qp(\d+)"[^>]*>(.*?)</p>', s, re.S):
    form[f"q{n}"] = "0"
r = urllib.request.urlopen(urllib.request.Request(f"{P}/quiz/submit?kid={kid}", data=urllib.parse.urlencode(form).encode())).read().decode()
open(f"{out}/result.html", "w").write(r)
PY
[ -s "$WORK/result.html" ] && PAGES+=("$WORK/result.html") || bad "could not save a quiz result page: $(tail -1 "$WORK/result.err")"
o=$(python3 -I "$R/tools/portal-a11y.py" contrast "http://127.0.0.1:$PP" "${PAGES[@]}" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "every portal page's text has the contrast a child needs (${#PAGES[@]} pages, both ends of the gradient)" \
  || bad "portal contrast:"$'\n'"$(grep -v '^  ok' <<<"$o")"
o=$(python3 -I "$R/tools/portal-a11y.py" targets "http://127.0.0.1:$PP" "${PAGES[@]}" 2>&1); rc=$?
[ "$rc" = 0 ] && ok "every control a child taps is at least 44px tall (links inside a sentence excepted)" \
  || bad "portal tap targets:"$'\n'"$(grep -v '^  ok\|inline link' <<<"$o")"
# The Learning home is read by seven year olds. Its parent's note sits behind a
# "For grown-ups" fold; outside it, no sentence may read above NZ Year 12
# (the note read at Year 15, research/portal-a11y-2026-10.md). Book titles are
# what stop this being lower: "Aotearoa New Zealand Histories, Years 7 to 10".
o=$(python3 -I "$R/tools/portal-a11y.py" reading "http://127.0.0.1:$PP" --max 12 "/learn?kid=$KID" 2>&1); rc=$?
[ "$rc" = 0 ] && grep -q '<summary>For grown-ups</summary>' <<<"$(curl -s "http://127.0.0.1:$PP/learn?kid=$KID")" \
  && ok "the Learning home reads at Year 12 or below, outside the For grown-ups fold" || bad "Learning home reading level:"$'\n'"$o"
# The checker itself: a page with a known failure must fail, or a pass means nothing.
printf '%s' '<html><style>body{background:linear-gradient(#4c1d95,#1e3a8a);color:#fff}.f{opacity:.4}.t{padding:2px}</style><p class="f">faint words here</p><a class="t" href="/">tiny</a>' > "$WORK/bad.html"
python3 -I "$R/tools/portal-a11y.py" contrast x "$WORK/bad.html" >/dev/null 2>&1 && bad "the contrast checker passed text at 40% opacity" \
  || ok "and the contrast checker fails text at 40% opacity, so its pass means something"
python3 -I "$R/tools/portal-a11y.py" targets x "$WORK/bad.html" >/dev/null 2>&1 && bad "the target checker passed a 21px link" \
  || ok "and the target checker fails a 21px link on its own"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
