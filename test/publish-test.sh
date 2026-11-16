#!/usr/bin/env bash
# genkan:summary=Proves tools/publish.sh refuses every kind of leak it says it catches, and that --check never publishes.
#
# tools/publish.sh is the only thing between this repo, whose history holds a
# household's real values, and the public one. It exports HEAD, scans it, and
# pushes only if the scan is clean. Nothing tested it until 2026-10-21. This
# plants each kind of leak it names in a commit of a throwaway clone and
# checks it is refused, and checks what must NOT be refused:
#
#   1. a clean tree passes --check, and --check pushes nothing
#   2. --help and an unknown flag export nothing at all
#   3. each leak is refused by name: a child's name (any case), the adapter's
#      MAC from config.env, a real-looking MAC, a VPN address, an inline
#      password, a bcrypt hash, a GitHub token, a private key, the author's
#      name outside LICENSE, DECISIONS.md and README.md, a secrets.env, and a
#      binary file (the app icons pass only while their checksum is the one
#      in publish.sh); and a database that does not answer refuses too
#   4. the author's name where it belongs, a guest role and the example VPN
#      address are not refused
#   5. a real run on a clean tree commits and pushes; on a leak, or a binary,
#      it pushes nothing. Until 2026-10-21 a binary was reported as a LEAK and
#      then published anyway: the refusal ran before the binary check.
#   6. an author with an apostrophe (O'Brien) can publish. Until 2026-10-21 the
#      name went into the SQL unquoted, the names query failed, and every scan
#      refused with "could not check".
#
# IT NEVER TOUCHES THE PUBLIC REPO OR THE HOUSEHOLD. The script runs from a
# clone in a temporary directory, whose config.env (written here) points
# GENKAN_PUBLIC_DIR at a temporary git repo whose origin is a temporary bare
# repo, and GENKAN_DB at a database of invented people. The suite refuses to
# start unless all three paths are inside its own temporary directory. Every
# planted secret is built at run time, so this file matches none of the
# patterns when the real scan reads it.
#
#   sudo not required. Needs docker, git, file and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_publish_test_$$"
for _t in docker git file; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

# The invented people. Built from pieces so the whole word appears nowhere in
# the repo, which would make the clean run fail on this file.
KID="Quor""vantha"
AUTHOR="Ngaio O'Bri""en"
ADAPTER=$(printf '%s:%s:%s:%s:%s:%s' 02 4e 7a 31 c0 9d)

echo "== a throwaway clone, a throwaway public repo, a database of invented people =="
SRC="$WORK/src"; PUB="$WORK/pub"; ORIGIN="$WORK/origin.git"
git clone -q "$R" "$SRC" 2>/dev/null && git -C "$SRC" checkout -q --detach "$(git -C "$R" rev-parse HEAD)" \
  || { echo "could not clone $R"; exit 1; }
# The script under test is the one in this checkout, committed or not.
cp "$R/tools/publish.sh" "$SRC/tools/publish.sh"
git init -q --bare "$ORIGIN"
git init -q -b main "$PUB" && git -C "$PUB" -c user.name=t -c user.email=t@example.invalid commit -q --allow-empty -m start \
  && git -C "$PUB" remote add origin "$ORIGIN" && git -C "$PUB" push -q origin main 2>/dev/null
git -C "$PUB" config user.name t; git -C "$PUB" config user.email t@example.invalid
printf 'GENKAN_PUBLIC_DIR=%q\nGENKAN_AUTHOR=%q\nKIDS_NIC_MAC=%q\n' "$PUB" "$AUTHOR" "$ADAPTER" > "$SRC/config.env"
. "$SRC/config.env"
for p in "$GENKAN_PUBLIC_DIR" "$ORIGIN" "$SRC"; do
  case "$p" in "$WORK"/*) ;; *) echo "REFUSING: $p is not inside $WORK"; exit 1;; esac
done
[ "$(git -C "$PUB" remote get-url origin)" = "$ORIGIN" ] || { echo "REFUSING: the throwaway public repo's origin is not the throwaway bare repo"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -n 5; echo "schema load failed"; exit 1; }
# config/db/seed.sql's three placeholder rows (child-11, child-14, child-16)
# are not people, but the scan would take them for names, and the tests use
# them. A household's own database has its own people instead.
sql "DELETE FROM children WHERE name ~ '^child-[0-9]+\$'" >/dev/null
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES ('$KID',10,'child','standard'),('Ngaio',44,'adult','adult'),('guest-kid',8,'child','young')" >/dev/null
grep -rqiIw "$KID" "$SRC" --exclude-dir=.git && { echo "REFUSING: the invented name is somewhere in the repo"; exit 1; }
ok "a clone at $(git -C "$SRC" rev-parse --short HEAD), a public repo and its origin, all under $WORK"

# pub <args>: run the script under test. Prints its output; status in $rc.
pub(){ out=$(cd "$SRC" && GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG" bash "$SRC/tools/publish.sh" "$@" 2>&1); rc=$?; }
pushed(){ git -C "$ORIGIN" rev-list --count main; }
BASE=$(git -C "$SRC" rev-parse HEAD)
# plant <label> <file> <content>: commit one file on top of the base.
plant(){ git -C "$SRC" checkout -q --detach "$BASE"; mkdir -p "$(dirname "$SRC/$2")"; printf '%s\n' "$3" > "$SRC/$2"
  git -C "$SRC" add -f "$2" && git -C "$SRC" -c user.name=t -c user.email=t@example.invalid commit -q -m "plant $1"; }

echo "== 1. a clean tree passes --check, and nothing is pushed =="
pub --check
[ "$rc" = 0 ] && grep -q "Nothing was published" <<<"$out" && ok "the tree as it is passes the scan" \
  || bad "the clean tree did not pass (rc $rc): $(grep -a LEAK <<<"$out" | head -5 | tr '\n' ' ')"
[ "$(pushed)" = 1 ] && ok "and --check pushed nothing" || bad "--check pushed: $(pushed) commits on origin"
[ -f "$PUB/README.md" ] && ok "the export is there to look at" || bad "--check exported nothing"

echo "== 2. --help and an unknown flag export nothing =="
for flag in --help --hlep; do
  rm -rf "${PUB:?}/README.md"; : > "$PUB/marker"
  pub "$flag"
  [ -f "$PUB/marker" ] && [ ! -f "$PUB/README.md" ] && [ "$(pushed)" = 1 ] && ok "$flag: nothing exported, nothing pushed (exit $rc)" \
    || bad "$flag touched the public repo"
done
rm -f "$PUB/marker"

echo "== 3. every leak it names is refused =="
pk="PRIV""ATE"; g="gh"; pw="pass""word"
while IFS='|' read -r label file content; do
  plant "$label" "$file" "$content"
  pub --check
  [ "$rc" = 1 ] && grep -q "REFUSING TO PUBLISH" <<<"$out" && grep -a "LEAK" <<<"$out" | grep -qF "$file" \
    && ok "refused: $label, and the file is named" || bad "$label was not refused (rc $rc): $(grep -a 'LEAK\|Clean' <<<"$out" | head -3 | tr '\n' ' ')"
done <<EOF
a child's name|docs/family.md|Ask $KID before bed.
a child's name in lower case|notes/a.md|$(tr '[:upper:]' '[:lower:]' <<<"$KID") has the tablet
the adapter's MAC from config.env|docs/nic.md|The card is $ADAPTER.
a real-looking MAC|docs/mac.md|seen $(printf '%s:%s:%s:%s:%s:%s' 3c 22 fb 9a 01 7e)
a VPN address|docs/vpn.md|ssh to $(printf '100.%s.7.9' 101)
an inline password|config/x.yaml|${pw}: "$(printf 'k%.0s' 1 2 3 4 5 6 7 8)"
a bcrypt hash|config/h.txt|$(printf '$%s$%s$%s' 2b 12 "$(printf 'A%.0s' $(seq 1 53))")
a GitHub token|tools/t.sh|TOKEN=${g}p_$(printf 'Z%.0s' $(seq 1 30))
a private key|keys/k.pem|-----BEGIN RSA $pk KEY-----
the author's name outside LICENSE|docs/thanks.md|Written by $AUTHOR.
EOF
# A name inside a word is not that name (\b): a test of the boundary, not a leak.
plant "inside a word" docs/w.md "x${KID}y"
pub --check
[ "$rc" = 0 ] && ok "not refused: the name inside a longer word" || bad "a name inside a word was refused: $(grep -a LEAK <<<"$out" | head -2)"
plant "secrets.env" secrets.env "X=1"
pub --check
[ "$rc" = 1 ] && grep -a LEAK <<<"$out" | grep -q "secrets.env" && ok "refused: a secrets.env in the tree" || bad "secrets.env not refused (rc $rc)"
git -C "$SRC" checkout -q --detach "$BASE"; mkdir -p "$SRC/docs"
printf '\x89PNG\r\n\x1a\n\0\0\0\rIHDR' > "$SRC/docs/shot.png"; git -C "$SRC" add docs/shot.png
git -C "$SRC" -c user.name=t -c user.email=t@example.invalid commit -q -m "plant png"; PNG=$(git -C "$SRC" rev-parse HEAD)
pub --check
[ "$rc" = 1 ] && grep -a LEAK <<<"$out" | grep -q "shot.png" && ok "refused: a binary file, which no scan can read" || bad "a binary was not refused (rc $rc)"
git -C "$SRC" checkout -q --detach "$BASE"
# The app icons are allowed by path and checksum, so a changed icon is a new
# image nobody has looked at: refused like any other.
printf 'x' >> "$SRC/dashboard/icons/genkan-192.png"
git -C "$SRC" -c user.name=t -c user.email=t@example.invalid commit -qam "change an icon"
pub --check
[ "$rc" = 1 ] && grep -a LEAK <<<"$out" | grep -q "genkan-192.png" && ok "refused: an allowed icon whose image has changed" || bad "a changed icon was not refused (rc $rc)"
git -C "$SRC" checkout -q --detach "$BASE"
out=$(cd "$SRC" && GENKAN_DB="genkan_no_such_db_$$" GENKAN_DB_ROLE=postgres PG_CONTAINER="$PG" bash "$SRC/tools/publish.sh" --check 2>&1); rc=$?
[ "$rc" = 1 ] && grep -q "COULD NOT CHECK" <<<"$out" && ok "refused: a database that does not answer, rather than guessing" || bad "no database, not refused (rc $rc)"

echo "== 4. what is not a leak =="
plant "fine" README.md "$(cat "$R/README.md")
Thanks to $AUTHOR, guest-kid, and the example address $(printf '100.64.%s.12' 0)."
pub --check
[ "$rc" = 0 ] && ok "the author in README.md, a guest role, and the example VPN address pass" \
  || bad "refused what it should not (rc $rc): $(grep -a LEAK <<<"$out" | head -3 | tr '\n' ' ')"

echo "== 5. a real run pushes only a clean tree =="
plant "leak for a real run" docs/family.md "Ask $KID."
pub "a test publish"
[ "$rc" = 1 ] && [ "$(pushed)" = 1 ] && ok "with a leak: refused, and origin has nothing new" || bad "a leaking real run: rc $rc, origin has $(pushed)"
# The binary check used to report LEAK and then publish anyway, because the
# refusal sat above it.
git -C "$SRC" checkout -q --detach "$PNG"
pub "a test publish"
[ "$rc" = 1 ] && [ "$(pushed)" = 1 ] && ok "with a binary: refused, and origin has nothing new" || bad "a real run with a binary: rc $rc, origin has $(pushed)"
git -C "$SRC" checkout -q --detach "$BASE"
pub "a test publish"
[ "$rc" = 0 ] && [ "$(pushed)" = 2 ] && [ "$(git -C "$ORIGIN" log -1 --format=%s main)" = "a test publish" ] \
  && git -C "$ORIGIN" cat-file -e main:README.md 2>/dev/null \
  && ok "clean: committed with the message given and pushed to (the throwaway) origin" || bad "a clean real run: rc $rc, origin has $(pushed): $(tail -n 3 <<<"$out")"

echo "== 6. an author called O'Brien =="
grep -q "'" <<<"$AUTHOR" && ! grep -q "COULD NOT CHECK" <<<"$out" \
  && ok "every run above was with an apostrophe in the author's name, and the names query answered" \
  || bad "the names query failed for an author with an apostrophe"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
