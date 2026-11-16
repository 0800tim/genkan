#!/usr/bin/env bash
# The AdGuard config a new box starts from, with its admin password in it,
# written OUTSIDE git. deploy.sh runs this; nothing else needs to.
#
#   bash config/adguard/seed.sh <repo>
#
# AdGuard copies /seed/AdGuardHome.yaml into its volume on its first boot and
# never reads it again (compose.yaml). That seed has to carry the admin
# password's bcrypt hash. Until 2026-10-20 deploy.sh wrote the hash into
# config/adguard/AdGuardHome.yaml itself, which is TRACKED in a public repo:
# the working tree was left modified, so genkan-upgrade refused to run on
# every freshly installed box, and a password hash sat one `git commit -a`
# from GitHub. Now:
#
#   config/adguard/AdGuardHome.yaml         the template, tracked, never written
#   config/adguard/AdGuardHome.yaml.local   the seed, gitignored (*.local), 0600
#
# What this does, in order:
#   1. A box an older deploy already wrote the hash into: the tracked file is
#      copied to the seed (hash and all), and put back to the template, but
#      only when the password line is the only thing changed in it. Any other
#      local edit is the household's, so it is left alone and said out loud.
#   2. No ADGUARD_PASS in secrets.env yet: a new password is made and stored.
#   3. No seed yet: one is written from the template with that password's hash.
# Run it again and nothing changes. The password reaches htpasswd on stdin,
# never on a command line, where `ps` would show it.
set -euo pipefail
R="${1:?usage: seed.sh <repo>}"
T="$R/config/adguard/AdGuardHome.yaml"
SEED="$R/config/adguard/AdGuardHome.yaml.local"
SECRETS="$R/secrets.env"
PLACEHOLDER='password: REPLACE_AT_DEPLOY_WITH_BCRYPT_HASH'

bcrypt_of(){   # password on stdin, hash on stdout
  local h
  h="$(docker run --rm -i httpd:2.4-alpine htpasswd -niBC 10 admin 2>/dev/null | head -1 | cut -d: -f2)"
  # AdGuard needs $2a/$2b bcrypt; httpd emits $2y, which AdGuard rejects.
  h="${h/\$2y\$/\$2b\$}"
  [[ "$h" =~ ^\$2b\$10\$.{53}$ ]] || { echo "seed.sh: could not make a bcrypt hash (is docker running?)" >&2; return 1; }
  printf '%s' "$h"
}

# 1. The hash an older deploy left in the tracked template.
if ! grep -q "$PLACEHOLDER" "$T"; then
  if [ ! -f "$SEED" ]; then
    install -m 0600 "$T" "$SEED"
    echo "AdGuard seed: moved the password hash an earlier deploy wrote into the tracked template to $(basename "$SEED")."
  fi
  if git -C "$R" rev-parse --git-dir >/dev/null 2>&1 && git -C "$R" cat-file -e "HEAD:config/adguard/AdGuardHome.yaml" 2>/dev/null; then
    # Only the password line may differ, or the household edited this file
    # and it is theirs. [:] rather than a bare colon only so tools/publish.sh's
    # inline-password scan does not read this pattern as a password.
    other=$(diff <(git -C "$R" show "HEAD:config/adguard/AdGuardHome.yaml") "$T" | grep '^[<>]' | grep -cv 'password[:] ' || true)
    if [ "$other" = 0 ]; then
      git -C "$R" show "HEAD:config/adguard/AdGuardHome.yaml" > "$T"
      echo "AdGuard seed: config/adguard/AdGuardHome.yaml is the template again, so the working tree is clean for genkan-upgrade."
    else
      echo "AdGuard seed: config/adguard/AdGuardHome.yaml has edits besides the password, so it was left as it is." >&2
      echo "  Its password line is safe in $(basename "$SEED"); put the template back with: git checkout config/adguard/AdGuardHome.yaml" >&2
    fi
  fi
fi

# 2. The password itself.
[ -f "$SECRETS" ] || install -m 0600 /dev/null "$SECRETS"
if ! grep -q '^ADGUARD_PASS=' "$SECRETS"; then
  APW="$(openssl rand -base64 18 | tr -d '/+=' | head -c 20)"
  { echo "ADGUARD_PASS=$APW"; echo "ADGUARD_URL=http://127.0.0.1:8853"; echo "ADGUARD_USER=admin"; } >> "$SECRETS"
  echo "AdGuard seed: generated the AdGuard admin password (it is in secrets.env)."
fi

# 3. The seed.
if [ ! -f "$SEED" ]; then
  APW="$(grep -m1 '^ADGUARD_PASS=' "$SECRETS" | cut -d= -f2-)"
  HASH="$(printf '%s' "$APW" | bcrypt_of)"
  umask 077
  sed "s|$PLACEHOLDER|password: $HASH|" "$T" > "$SEED.tmp"
  grep -q "password: $HASH" "$SEED.tmp" || { rm -f "$SEED.tmp"; echo "seed.sh: the template has no password placeholder to fill" >&2; exit 1; }
  mv "$SEED.tmp" "$SEED"; chmod 0600 "$SEED"
  echo "AdGuard seed: wrote $(basename "$SEED") with the admin password's hash (only read on AdGuard's first boot)."
fi
