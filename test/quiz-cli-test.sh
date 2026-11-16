#!/usr/bin/env bash
# genkan:summary=genkan-quiz, the bank manager an agent drives: list, validate, install, remove, stats, reload.
#
# bin/genkan-quiz is how a bank written as a file gets onto the portal, and no
# suite ran it (research/test-coverage-2026-10-17.md). This runs every command
# against a bank directory of its own and a database of its own:
#
#   1. list: every bank with its ramp; a file that is not JSON is listed, not fatal
#   2. validate: a good bank passes, a bad one fails, a missing file is refused
#   3. install: a new bank lands; an existing one needs --force; a bad name, a
#      bad id or a bank that fails is refused and nothing is left behind
#   4. install checks the directory it installed INTO, and a failed --force
#      puts the old bank back rather than leaving none
#   5. remove: the file goes; an unknown id or a path is refused
#   6. stats: one child's minutes, rounds and levels, and everybody's
#   7. reload never touches the household's portal from a test
#
# IT NEVER TOUCHES THE HOUSEHOLD: QUIZ_DIR is a scratch folder, the database is
# its own, and the portal unit and container it may signal are names that do
# not exist (this box runs a real kids-portal.service).
#
#   sudo not required. Needs docker, node and python3.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_quizcli_test_$$"
for _t in docker node python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }
QD="$WORK/quizzes"; mkdir -p "$QD"
for b in astronomy times-tables chess-basics; do cp "$R/portal/quizzes/$b.json" "$QD/"; done
GQ(){ QUIZ_DIR="$QD" PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent \
        PORTAL_UNIT=genkan-test-no-such-portal.service PORTAL_CONTAINER=genkan-test-no-such-portal \
        bash "$R/bin/genkan-quiz" "$@" 2>&1; }
# mk <out> <python editing d> [source bank]
mk(){ python3 - "$R/portal/quizzes/${3:-astronomy}.json" "$1" "$2" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
exec(sys.argv[3])
json.dump(d, open(sys.argv[2], "w"))
PY
}

echo "== 1. list =="
o=$(GQ list); rc=$?
[ "$rc" = 0 ] && [ "$(grep -cE '^(astronomy|times-tables|chess-basics) ' <<<"$o")" = 3 ] && ok "lists the three banks in its own directory" || bad "list: $o"
grep -E '^times-tables ' <<<"$o" | grep -qE '[0-9]+/[0-9]+/[0-9]+/[0-9]+/[0-9]+' && ok "with each bank's difficulty ramp" || bad "no ramp: $(grep times-tables <<<"$o")"
mk "$WORK/flat.json" 'd["id"]="flat-bank"
for q in d["questions"]: q.pop("difficulty", None)'
cp "$WORK/flat.json" "$QD/flat-bank.json"; printf 'not json at all' > "$QD/broken-file.json"
o=$(GQ list); rc=$?
[ "$rc" = 0 ] && grep -E '^flat-bank ' <<<"$o" | grep -q 'flat' && grep -q 'UNREADABLE' <<<"$o" \
  && ok "a bank with no difficulty says flat, and a file that is not JSON is listed as unreadable, not fatal" || bad "list with odd files: rc $rc $o"
rm -f "$QD/flat-bank.json" "$QD/broken-file.json"

echo "== 2. validate =="
o=$(GQ validate "$R/portal/quizzes/astronomy.json"); [ $? = 0 ] && grep -q "PASS  astronomy.json" <<<"$o" && ok "a good bank passes" || bad "validate good: $o"
mk "$WORK/three.json" 'd["questions"][0]["choices"] = d["questions"][0]["choices"][:3]'
o=$(GQ validate "$WORK/three.json"); [ $? != 0 ] && grep -q "exactly 4" <<<"$o" && ok "a bad one fails, and says why" || bad "validate bad: $o"
o=$(GQ validate "$WORK/nope.json"); [ $? != 0 ] && grep -q "no such file" <<<"$o" && ok "a missing file is refused" || bad "validate missing: $o"

echo "== 3. install =="
mk "$WORK/my-stars.json" 'd["id"]="my-stars"; d["title"]="My stars"'
o=$(GQ install "$WORK/my-stars.json"); rc=$?
[ "$rc" = 0 ] && [ -f "$QD/my-stars.json" ] && grep -q "installed $QD/my-stars.json" <<<"$o" && ok "a new bank is installed into its directory" || bad "install: rc $rc $o"
[ "$(stat -c %a "$QD/my-stars.json")" = 644 ] && ok "readable by the portal (0644)" || bad "mode $(stat -c %a "$QD/my-stars.json")"
o=$(GQ install "$WORK/my-stars.json"); [ $? != 0 ] && grep -q "already exists. Use --force" <<<"$o" && ok "installing it again needs --force" || bad "reinstall: $o"
mk "$WORK/my-stars.json" 'd["id"]="my-stars"; d["title"]="My stars, again"'
o=$(GQ install "$WORK/my-stars.json" --force); [ $? = 0 ] && grep -q '"My stars, again"' "$QD/my-stars.json" && ok "--force replaces it" || bad "--force: $o"
cp "$WORK/my-stars.json" "$WORK/notes.txt"
o=$(GQ install "$WORK/notes.txt"); [ $? != 0 ] && grep -q "must be named <id>.json" <<<"$o" && ok "a file not named <id>.json is refused" || bad "bad name: $o"
cp "$WORK/my-stars.json" "$WORK/Bad_ID.json"
o=$(GQ install "$WORK/Bad_ID.json"); [ $? != 0 ] && grep -q "bad bank id" <<<"$o" && [ ! -e "$QD/Bad_ID.json" ] && ok "an id with capitals or underscores is refused" || bad "bad id: $o"
cp "$WORK/my-stars.json" "$WORK/other-name.json"
o=$(GQ install "$WORK/other-name.json"); [ $? != 0 ] && [ ! -e "$QD/other-name.json" ] && grep -q "does not match filename" <<<"$o" \
  && ok "a bank whose id is not its file name is refused, and not left behind" || bad "id mismatch: $o"
cp "$WORK/three.json" "$WORK/three-q.json"; sed -i 's/"id": "astronomy"/"id": "three-q"/' "$WORK/three-q.json"
o=$(GQ install "$WORK/three-q.json"); [ $? != 0 ] && [ ! -e "$QD/three-q.json" ] && grep -q "did not pass" <<<"$o" \
  && ok "a bank that fails the rules is not installed" || bad "bad bank installed: $o"

echo "== 4. the directory it installed into =="
# A broken bank already in THIS directory (not the repo's): the set no longer
# passes, so a new bank must not go in on top of it unnoticed.
printf '{"id":"rotten","title":"Rotten"}' > "$QD/rotten.json"
mk "$WORK/new-one.json" 'd["id"]="new-one"; d["title"]="New one"'
o=$(GQ install "$WORK/new-one.json"); rc=$?
[ "$rc" != 0 ] && [ ! -e "$QD/new-one.json" ] && grep -q "rotten.json" <<<"$o" \
  && ok "install checks the directory it installed into, and names the bank that broke it" || bad "installed into a broken directory: rc $rc ($(tail -3 <<<"$o" | tr '\n' ' '))"
before=$(sha256sum < "$QD/my-stars.json")
mk "$WORK/my-stars.json" 'd["id"]="my-stars"; d["title"]="My stars, third go"'
o=$(GQ install "$WORK/my-stars.json" --force); rc=$?
[ "$rc" != 0 ] && [ -f "$QD/my-stars.json" ] && [ "$(sha256sum < "$QD/my-stars.json")" = "$before" ] \
  && ok "a --force that fails puts the old bank back, not none" || bad "failed --force: rc $rc, file $([ -f "$QD/my-stars.json" ] && echo changed || echo GONE)"
rm -f "$QD/rotten.json"

echo "== 5. remove =="
o=$(GQ remove my-stars); [ $? = 0 ] && [ ! -e "$QD/my-stars.json" ] && grep -q "history kept" <<<"$o" && ok "remove takes the file away and says the history stays" || bad "remove: $o"
o=$(GQ remove no-such-bank); [ $? != 0 ] && grep -q "no bank 'no-such-bank'" <<<"$o" && ok "an unknown id is refused" || bad "remove unknown: $o"
o=$(GQ remove "../quizzes/astronomy"); [ $? != 0 ] && [ -f "$QD/astronomy.json" ] && ok "a path is refused, and nothing outside its name is touched" || bad "remove path: $o"

echo "== 6. stats =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { bad "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -3; bad "schema load"; exit 1; }
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('Moana',10,'child','young');" >/dev/null
M=$(sql "SELECT id FROM children WHERE name='Moana'")
o=$(GQ stats Moana)
grep -q "no quiz minutes earned yet" <<<"$o" && grep -q "no rounds recorded yet" <<<"$o" && ok "a child with no history: friendly lines, not errors" || bad "empty stats: $o"
sql "INSERT INTO time_events(child_id,minutes,kind,reason,by) VALUES ($M,10,'earn','quiz:times-tables','portal'),($M,12,'earn','quiz:times-tables','portal');" >/dev/null
o=$(GQ stats Moana)
grep -E "times-tables +2 passes, +22 min" <<<"$o" >/dev/null && ok "one child's quiz minutes, per bank" || bad "stats Moana: $(head -3 <<<"$o")"
o=$(GQ stats); grep -E "Moana +times-tables +2 passes" <<<"$o" >/dev/null && ok "and everybody's, with no name given" || bad "stats all: $(head -3 <<<"$o")"
o=$(GQ stats Nobody); grep -q "unknown kid" <<<"$o" && ok "an unknown child is refused" || bad "stats unknown: $o"
o=$(GQ stats "Moana';--"); grep -q "bad name" <<<"$o" && ok "and a quote in a name never reaches SQL" || bad "stats injection: $o"

echo "== 7. reload =="
o=$(GQ reload); rc=$?
[ "$rc" = 0 ] && ! grep -q "^reloaded" <<<"$o" && ok "reload with no such portal running signals nothing and exits 0" || bad "reload: $o"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
