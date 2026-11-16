#!/usr/bin/env bash
# genkan:summary=AdGuard's admin password hash is written outside git, and a box that had it in the tracked file is cleaned up.
#
# config/adguard/seed.sh (run by deploy.sh) writes AdGuard's seed config, with
# the admin password's bcrypt hash in it, to a gitignored file. It used to go
# into the tracked config/adguard/AdGuardHome.yaml, leaving every new box's
# repo modified (so genkan-upgrade refused) and a hash one commit from GitHub.
# Each case runs in a throwaway clone of this repo, never the real one:
#
#   1. a new box: a password is made, the seed carries a hash that really is
#      that password's, the repo is clean, the seed is 0600 and ignored by git
#   2. run again: nothing changes, no second password
#   3. a box with a password but no seed (every box deployed before this): the
#      seed is made from that password, which is not changed
#   4. a box an older deploy wrote the hash into: the hash moves to the seed,
#      the tracked file is the template again, the repo is clean
#   5. the same, but the household also edited that file: their edit is kept
#      and nothing is lost
#   6. compose mounts the seed, and refuses to invent it
#
#   sudo not required. Needs git, docker (httpd:2.4-alpine, for htpasswd) and
#   python3 with bcrypt.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
for _t in git docker python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
python3 -c "import bcrypt" 2>/dev/null || { echo "MISSING: python3 bcrypt (pip install bcrypt)"; exit 1; }
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
T=config/adguard/AdGuardHome.yaml
SEEDF=config/adguard/AdGuardHome.yaml.local

# A clone of the committed repo, with this working tree's seed.sh, .gitignore
# and template laid over it, committed, so the clone starts clean.
clone(){ rm -rf "$WORK/c"; git clone -q "$R" "$WORK/c"
  for f in config/adguard/seed.sh .gitignore "$T"; do cp "$R/$f" "$WORK/c/$f"; done
  git -C "$WORK/c" add config/adguard/seed.sh .gitignore "$T"
  git -C "$WORK/c" -c user.email=t@t -c user.name=t commit -qm "test base" >/dev/null 2>&1 || true; }
seed(){ bash "$WORK/c/config/adguard/seed.sh" "$WORK/c" 2>&1; }
hash_in(){ sed -n 's/^ *password: //p' "$1"; }
verifies(){ python3 -c 'import bcrypt,sys; h=sys.argv[2].replace("$2b$","$2b$",1).encode(); sys.exit(0 if bcrypt.checkpw(sys.argv[1].encode(), h) else 1)' "$1" "$2"; }
clean(){ [ -z "$(git -C "$WORK/c" status --porcelain)" ]; }
pw(){ grep -m1 '^ADGUARD_PASS=' "$WORK/c/secrets.env" | cut -d= -f2-; }

echo "== 1. a new box =="
clone
o=$(seed)
P=$(pw); H=$(hash_in "$WORK/c/$SEEDF")
[ -n "$P" ] && [ "${#P}" -ge 16 ] && ok "a password is made and kept in secrets.env" || bad "no password: $o"
[ -n "$H" ] && verifies "$P" "$H" && ok "the seed carries a bcrypt hash that really is that password's" || bad "seed hash '$H' does not verify ($o)"
[[ "$H" == \$2b\$* ]] && ok "as \$2b, the form AdGuard accepts (httpd's \$2y is not)" || bad "hash prefix: ${H:0:4}"
grep -q 'REPLACE_AT_DEPLOY_WITH_BCRYPT_HASH' "$WORK/c/$T" && ok "the tracked template still holds only the placeholder" || bad "the tracked file was written to"
clean && ok "so the repo is clean, and genkan-upgrade will run" || bad "repo not clean: $(git -C "$WORK/c" status --porcelain | head -3)"
[ "$(stat -c %a "$WORK/c/$SEEDF")" = 600 ] && ok "the seed is mode 600" || bad "seed mode $(stat -c %a "$WORK/c/$SEEDF")"
git -C "$WORK/c" check-ignore -q "$SEEDF" && ok "and git ignores it" || bad "the seed is not ignored by git"
[ "$(diff <(sed 's/^ *password: .*//' "$WORK/c/$T") <(sed 's/^ *password: .*//' "$WORK/c/$SEEDF") | wc -l)" = 0 ] \
  && ok "the seed is the template with only the password line filled in" || bad "seed differs from the template elsewhere"

echo "== 2. run again =="
before=$(sha256sum "$WORK/c/$SEEDF" "$WORK/c/secrets.env")
o=$(seed)
[ "$(sha256sum "$WORK/c/$SEEDF" "$WORK/c/secrets.env")" = "$before" ] && [ -z "$o" ] && ok "nothing changes and nothing is said" || bad "second run changed something: $o"

echo "== 3. a box deployed before this: a password, no seed =="
clone
printf 'ADGUARD_PASS=AnOlderPassword1234\nADGUARD_URL=http://127.0.0.1:8853\nADGUARD_USER=admin\n' > "$WORK/c/secrets.env"
o=$(seed)
[ "$(pw)" = AnOlderPassword1234 ] && [ "$(grep -c '^ADGUARD_PASS=' "$WORK/c/secrets.env")" = 1 ] && ok "the existing password is kept, not replaced" || bad "password changed: $o"
verifies AnOlderPassword1234 "$(hash_in "$WORK/c/$SEEDF")" && ok "and the seed is made from it" || bad "seed not from the existing password: $o"

echo "== 4. a box an older deploy wrote the hash into =="
clone
printf 'ADGUARD_PASS=LegacyPass99\n' > "$WORK/c/secrets.env"
OLD=$(python3 -c 'import bcrypt; print(bcrypt.hashpw(b"LegacyPass99", bcrypt.gensalt(10)).decode())')
sed -i "s|password: REPLACE_AT_DEPLOY_WITH_BCRYPT_HASH|password: $OLD|" "$WORK/c/$T"
clean && bad "the simulated old deploy did not dirty the repo, so this proves nothing" || ok "(an old deploy's hash in the tracked file: the repo is dirty, as on such a box)"
o=$(seed)
[ "$(hash_in "$WORK/c/$SEEDF")" = "$OLD" ] && ok "the hash moves to the seed exactly, so AdGuard's password does not change" || bad "seed hash: $(hash_in "$WORK/c/$SEEDF") ($o)"
grep -q 'REPLACE_AT_DEPLOY_WITH_BCRYPT_HASH' "$WORK/c/$T" && clean && ok "the tracked file is the template again and the repo is clean" || bad "not cleaned: $(git -C "$WORK/c" status --porcelain | head -2) ($o)"
grep -q "template again" <<<"$o" && ok "and it says what it did" || bad "said: $o"

echo "== 5. the same, with the household's own edit in that file =="
clone
printf 'ADGUARD_PASS=LegacyPass99\n' > "$WORK/c/secrets.env"
sed -i "s|password: REPLACE_AT_DEPLOY_WITH_BCRYPT_HASH|password: $OLD|" "$WORK/c/$T"
sed -i '0,/^dns:/s//dns:\n  # a note the household added/' "$WORK/c/$T"
o=$(seed)
grep -q "a note the household added" "$WORK/c/$T" && [ "$(hash_in "$WORK/c/$SEEDF")" = "$OLD" ] \
  && ok "their edit stays, the hash is still safe in the seed" || bad "household edit: $o"
grep -q "left as it is" <<<"$o" && grep -q "git checkout config/adguard/AdGuardHome.yaml" <<<"$o" \
  && ok "and it says why, and what to run" || bad "said: $o"

echo "== 6. compose =="
# From a scratch copy with empty env files: compose.yaml requires secrets.env,
# which a fresh checkout does not have, so reading the repo's own copy only
# worked on a box that already held the household's secrets (found by the
# full pass on a clean worktree, 2026-10-20).
mkdir -p "$WORK/cc"; cp "$R/compose.yaml" "$WORK/cc/"; for f in secrets.env config.env portal.env; do : > "$WORK/cc/$f"; done
src=$(docker compose -f "$WORK/cc/compose.yaml" --profile island config --format json 2>/dev/null | python3 -c '
import json,sys
d=json.load(sys.stdin)
for v in d["services"]["adguard"]["volumes"]:
    if v.get("target")=="/seed/AdGuardHome.yaml": print(v["source"], v.get("read_only"), v.get("bind",{}).get("create_host_path"))')
case "$src" in */config/adguard/AdGuardHome.yaml.local\ True\ False) ok "AdGuard is seeded from the gitignored copy, read only, never an invented directory";;
  *) bad "compose seed mount: '$src'";; esac
grep -q 'config/adguard/seed.sh' "$R/deploy.sh" && ! grep -q 'sed -i "s|password: REPLACE_AT_DEPLOY' "$R/deploy.sh" \
  && ok "deploy.sh runs seed.sh and no longer writes into the tracked file" || bad "deploy.sh still writes the hash into the tracked file"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
