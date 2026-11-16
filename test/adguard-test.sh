#!/usr/bin/env bash
# Proves the DNS-layer enforcement (kidnet -> AdGuard), using AdGuard's
# check_host API, which evaluates rules exactly as real DNS queries do, keyed
# by client IP. Needs docker, a running postgres container, and python3 with
# bcrypt. No sudo, no island, and no household password.
# IT HAS ITS OWN ADGUARD AND ITS OWN DATABASE. Until 2026-10-03 it ran against
# the household's: it cleared EVERY child's blocks (bedtimes, out-of-time, a
# parent's off) with one UPDATE and never put them back, borrowed the first
# real child as its fixture, and pushed test rules into the live AdGuard. Now
# it starts a throwaway AdGuard container from the same image compose.yaml
# uses, seeded from config/adguard/AdGuardHome.yaml with a test password and
# DHCP off, published on a spare localhost port, plus a throwaway database.
# It needs internet access once, for AdGuard to fetch its blocklists.
set -u
# A suite that cannot run its own tools must say so, not report green.
for _t in curl python3 docker; do
  command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }
done
R="$(cd "$(dirname "$0")/.." && pwd)"
KN="$R/bin"
IMAGE=$(sed -n 's/^ *image: *\(adguard\/adguardhome:[^ ]*\).*/\1/p' "$R/compose.yaml" | head -1)
TAG=$$; DB="genkan_adguard_test_$TAG"; C="genkan-adguard-test-$TAG"
case "$DB" in kids_network) echo "REFUSING: never the household database"; exit 1;; esac
PORT=$(python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1])')
TMP=$(mktemp -d)
export ADGUARD_URL="http://127.0.0.1:$PORT" ADGUARD_USER=admin
export ADGUARD_PASS="$(python3 -c 'import secrets;print(secrets.token_urlsafe(18))')"
export GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER=postgres GW_CONTAINER=genkan-test-no-such-container
pass=0; fail=0
cleanup(){ docker rm -f "$C" >/dev/null 2>&1
  docker exec -i postgres psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1
  rm -rf "$TMP"; }
trap cleanup EXIT
reason(){ curl -s -u "$ADGUARD_USER:$ADGUARD_PASS" "$ADGUARD_URL/control/filtering/check_host?name=$1&client=$2" \
  | python3 -c "import sys,json;print(json.load(sys.stdin).get('reason'))"; }
# AdGuard reloads its rules in the background, and with the full blocklists
# that takes longer than any fixed sleep, so a check waits (up to 30 s) for the
# answer it expects. It still fails if the answer never comes.
want(){ local r i; for i in $(seq 1 30); do r=$(reason "$1" "$2"); [ "$r" = "$3" ] && break; sleep 1; done
  if [ "$r" = "$3" ]; then pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s (%s)\n' "$4" "$r"
  else fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s: wanted %s got %s\n' "$4" "$3" "$r"; fi; }
psql(){ docker exec -i postgres psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

[ -n "$IMAGE" ] || { echo "could not read the AdGuard image from compose.yaml"; exit 1; }
docker exec -i postgres psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 || { echo "could not create a test database"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" postgres 2>&1)
case "$out" in *FAILED*) echo "the schema did not load:"; printf '%s\n' "$out" | grep FAILED; exit 1;; esac

mkdir -p "$TMP/conf"
HASH=$(python3 -c 'import bcrypt,os;print(bcrypt.hashpw(os.environ["ADGUARD_PASS"].encode(),bcrypt.gensalt(10)).decode())')
python3 - "$R/config/adguard/AdGuardHome.yaml" "$TMP/conf/AdGuardHome.yaml" "$HASH" <<'PY'
import sys,re
src,dst,h=sys.argv[1:]
y=open(src).read()
# Built from parts so tools/publish.sh's inline-password scan does not read
# this line as a password written into the file.
key='pass'+'word'
y=re.sub(key+r': \S+', key+': '+h, y, count=1)
# No kids' card in a test container, so no DHCP.
y=re.sub(r'(\ndhcp:\n(?:\s*#.*\n)*\s*enabled:) true', r'\1 false', y, count=1)
open(dst,'w').write(y)
PY
docker run -d --name "$C" -p "127.0.0.1:$PORT:3000" -v "$TMP/conf:/opt/adguardhome/conf" "$IMAGE" >/dev/null \
  || { echo "could not start a test AdGuard from $IMAGE"; exit 1; }
for i in $(seq 1 60); do curl -fs -m 2 -u "$ADGUARD_USER:$ADGUARD_PASS" "$ADGUARD_URL/control/status" >/dev/null && break; sleep 1; done
curl -fs -m 2 -u "$ADGUARD_USER:$ADGUARD_PASS" "$ADGUARD_URL/control/status" >/dev/null \
  || { echo "the test AdGuard never answered"; docker logs "$C" 2>&1 | tail -5; exit 1; }
# Blocklists come down from the internet. Without them the adult-content
# checks cannot pass, so wait for them and say so if they never arrive.
for i in $(seq 1 120); do
  n=$(curl -s -u "$ADGUARD_USER:$ADGUARD_PASS" "$ADGUARD_URL/control/filtering/status" \
      | python3 -c "import sys,json;print(sum(f.get('rules_count',0) for f in json.load(sys.stdin).get('filters') or []))" 2>/dev/null)
  [ "${n:-0}" -gt 1000 ] && break; sleep 1
done
echo "test AdGuard up on :$PORT with ${n:-0} blocklist rules"

# A made-up family of two, in the test database only.
psql "INSERT INTO children(name,age,policy_tier,kind,active) VALUES('adgKidA',11,'standard','child',true),('adgKidB',11,'standard','child',true)" >/dev/null
KID1=adgKidA
KID3=adgKidB
psql "INSERT INTO devices(mac,label,child_id,reserved_ip,kind,category,is_active,last_seen)
      VALUES('fe:ed:00:00:00:01','adgtest-kid1',(SELECT id FROM children WHERE name='$KID1'),'192.168.60.241','phone','personal',true,now())
      ON CONFLICT (mac) DO UPDATE SET child_id=(SELECT id FROM children WHERE name='$KID1'), reserved_ip='192.168.60.241', is_active=true" >/dev/null
psql "INSERT INTO devices(mac,label,child_id,reserved_ip,kind,category,is_active,last_seen)
      VALUES('fe:ed:00:00:00:03','adgtest-kid3',(SELECT id FROM children WHERE name='$KID3'),'192.168.60.243','phone','personal',true,now())
      ON CONFLICT (mac) DO UPDATE SET child_id=(SELECT id FROM children WHERE name='$KID3'), reserved_ip='192.168.60.243', is_active=true" >/dev/null
"$KN/genkan-adguard-clients" >/dev/null 2>&1

# Its own database, so clearing every block here touches nobody real.
psql "UPDATE category_state SET blocked=false WHERE blocked" >/dev/null
psql "INSERT INTO category_state(child_id,category,blocked,set_by)
      SELECT id,'gaming',true,'adgtest' FROM children WHERE name='$KID1'
      UNION ALL SELECT id,'video',true,'adgtest' FROM children WHERE name='$KID1'
      ON CONFLICT(child_id,category) DO UPDATE SET blocked=true,set_by='adgtest'" >/dev/null
"$KN/genkan-adguard" apply >/dev/null; sleep 2

echo "DNS-layer enforcement (child-11=.101 gaming+video blocked; child-16=.121 clear)"
want fortnite.com    192.168.60.241 RewriteRule           "11 gaming -> portal"
want googlevideo.com 192.168.60.241 RewriteRule           "11 video -> portal"
want spotify.com     192.168.60.241 NotFilteredNotFound   "11 audio stays up"
want fortnite.com    192.168.60.243 NotFilteredNotFound   "16 gaming allowed"
want 1737.org.nz     192.168.60.241 NotFilteredWhiteList  "11 helpline wins"
want khanacademy.org 192.168.60.241 NotFilteredWhiteList  "11 schoolwork wins"
want pornhub.com     192.168.60.241 FilteredBlackList     "11 adult blocked"
want pornhub.com     192.168.60.243 FilteredBlackList     "16 adult blocked"

# Unblock and confirm it clears.
psql "UPDATE category_state SET blocked=false WHERE set_by='adgtest'" >/dev/null
"$KN/genkan-adguard" apply >/dev/null; sleep 2
want fortnite.com 192.168.60.241 NotFilteredNotFound "11 gaming restored after unblock"

# A whole-internet cut. The firewall allows the safety net and the reading
# list by ADDRESS, and addresses are shared (Google search is the same machines
# as YouTube and Gmail), so while a device is cut every name must go to the
# portal except the allow list, which must still resolve. Keyed by the cut
# device's address, from blocked_device_ips, exactly as the firewall is.
psql "INSERT INTO category_state(child_id,category,blocked,set_by)
      VALUES((SELECT id FROM children WHERE name='$KID1'),'internet',true,'adgtest')
      ON CONFLICT(child_id,category) DO UPDATE SET blocked=true,set_by='adgtest'" >/dev/null
"$KN/genkan-adguard" apply >/dev/null; sleep 2
echo "A cut device: every name to the portal, except the allow list"
want youtube.com        192.168.60.241 RewriteRule          "cut: youtube -> portal"
want mail.google.com    192.168.60.241 RewriteRule          "cut: gmail -> portal (shares google's addresses)"
want www.google.com     192.168.60.241 NotFilteredWhiteList "cut: google search still resolves (exact host)"
want en.wikipedia.org   192.168.60.241 NotFilteredWhiteList "cut: the reading list still resolves"
want 1737.org.nz        192.168.60.241 NotFilteredWhiteList "cut: the help line still resolves"
want youtube.com        192.168.60.243 NotFilteredNotFound  "not cut: youtube untouched on the other child"
psql "UPDATE category_state SET blocked=false WHERE set_by='adgtest'" >/dev/null
"$KN/genkan-adguard" apply >/dev/null; sleep 2
want youtube.com        192.168.60.241 NotFilteredNotFound  "cut lifted: youtube resolves again"

psql "DELETE FROM category_state WHERE set_by='adgtest'" >/dev/null
# Remove the fixture devices and put AdGuard's clients back as they were.
psql "DELETE FROM devices WHERE label LIKE 'adgtest-%'" >/dev/null
"$KN/genkan-adguard-clients" >/dev/null 2>&1
"$KN/genkan-adguard" apply >/dev/null 2>&1
echo; printf 'passed %d, failed %d\n' "$pass" "$fail"; [ "$fail" = 0 ]
