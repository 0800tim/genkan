#!/usr/bin/env bash
# Proves per-service byte accounting: learned IPs, per-device counters, and the
# daily rollup that turns them into "how much Netflix did Ben watch".
# Uses a throwaway netns and synthetic counters, so no real traffic is needed.
set -u
# A suite that cannot run its own tools must say so, not report green.
for _t in nft python3 docker; do
  command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }
done
R="$(cd "$(dirname "$0")/.." && pwd)"
NS=svcmetertest
pass=0; fail=0
ok(){ pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
# ITS OWN DATABASE, exported so every script this suite calls (the meters,
# and the kidnet the meter calls in turn) uses it. Throwaway children in the
# household database were safer than borrowing a real one, but the meters act
# on EVERY child in the database they are pointed at.
DB="genkan_svcmeter_test_$$"
case "$DB" in kids_network) echo "REFUSING: never the household database"; exit 1;; esac
export GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER=postgres GW_CONTAINER=genkan-test-no-such-container
psql(){ docker exec -i postgres psql -U postgres -d "$DB" -tAc "$1" </dev/null; }
# Its own throwaway child. It used to take "the first child", which is a real
# child, and every run deleted their service usage for the day. Deleting the
# throwaway cascades away the usage it wrote.
cleanup(){ ip netns del $NS 2>/dev/null
  docker exec -i postgres psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1
  psql "DELETE FROM service_ips WHERE host(ip)='203.0.113.55'" >/dev/null
  psql "DELETE FROM devices WHERE label='svc-meter-test'" >/dev/null
  psql "DELETE FROM children WHERE name='svc-meter-test-kid'" >/dev/null; }
trap cleanup EXIT
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cleanup
docker exec -i postgres psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 \
  || { echo "could not create a test database"; exit 1; }
docker exec -i postgres psql -U postgres -qc "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null 2>&1
out=$(bash "$R/config/db/load.sh" "$DB" postgres 2>&1)
case "$out" in *FAILED*) echo "the schema did not load:"; printf '%s\n' "$out" | grep FAILED; exit 1;; esac

CID=$(psql "INSERT INTO children(name,age,policy_tier,kind,active) VALUES('svc-meter-test-kid',10,'standard','child',true) RETURNING id" | head -1)
[[ "$CID" =~ ^[0-9]+$ ]] || { echo "could not create the throwaway child"; exit 1; }
KID=svc-meter-test-kid
ip netns add $NS
ip netns exec $NS nft -f "$R/config/nftables/kids.nft"

# A device owned by the throwaway child, and a YouTube address learned from "DNS".
psql "INSERT INTO devices(mac,label,child_id,reserved_ip,kind,category,is_active,last_seen)
      VALUES('cc:dd:ee:00:00:77','svc-meter-test',$CID,'192.168.60.210','phone','personal',true,now())
      ON CONFLICT (mac) DO UPDATE SET child_id=$CID, reserved_ip='192.168.60.210', label='svc-meter-test'" >/dev/null
psql "INSERT INTO service_ips(ip,service_id,seen) SELECT '203.0.113.55', id, now() FROM services WHERE name='youtube'
      ON CONFLICT (ip,service_id) DO UPDATE SET seen=now()" >/dev/null

echo "Per-service byte accounting"
# NEVER SEND ADGUARD A MADE-UP PASSWORD. This read ADGUARD_PASS="${ADGUARD_PASS:-x}",
# which handed the household's real AdGuard the literal password "x" on every
# call. AdGuard counts failed logins (auth_attempts: 5) and then blocks the
# client for block_auth_min, fifteen minutes by default. So running this suite
# on the live box locked Genkan's own workers out of AdGuard, and for a quarter
# of an hour the meter could not push a single DNS rule: the firewall still cut
# a child, but the captive portal redirect never followed. It happened on
# 2026-09-09 at 15:41 and the meter said "the AdGuard rule refresh FAILED" once
# a minute the whole time, into a log nobody was reading.
#
# Every worker guards its AdGuard call with [ -n "${ADGUARD_PASS:-}" ], so an
# EMPTY password is the supported way to say "skip the DNS half", which is what
# a firewall test wants anyway. db-role-test.sh and schedule-test.sh already
# did it this way.
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1
ip netns exec $NS nft list set inet kids svc_youtube_ips 2>/dev/null | grep -q '203.0.113.55' \
  && ok "learned YouTube address loaded into the firewall set" || bad "service IP set not populated"
ip netns exec $NS nft list chain inet kids servicemetering >/dev/null 2>&1 \
  && ok "metering chain created" || bad "metering chain missing"
ip netns exec $NS nft list chain inet kids servicemetering 2>/dev/null | grep -qE 'drop|reject' \
  && bad "metering chain contains a verdict (must only count)" || ok "metering chain only counts, never blocks"

# Synthetic traffic: 5 MB from that device to YouTube.
ip netns exec $NS nft add element inet kids svc_youtube_dev "{ 192.168.60.210 counter packets 400 bytes 5242880 }" 2>/dev/null
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1
B=$(psql "SELECT bytes FROM service_usage u JOIN services s ON s.id=u.service_id
          WHERE u.child_id=$CID AND u.day=CURRENT_DATE AND s.name='youtube'")
[ "${B:-0}" -ge 5000000 ] && ok "5MB attributed to $KID as YouTube (got ${B:-0} bytes)" || bad "bytes not recorded (got '${B:-0}')"
M=$(psql "SELECT used_min FROM service_usage u JOIN services s ON s.id=u.service_id
          WHERE u.child_id=$CID AND u.day=CURRENT_DATE AND s.name='youtube'")
[ "${M:-0}" -ge 1 ] && ok "counted an active minute (above the idle threshold)" || bad "no active minute"

# A trickle must NOT count as active use.
ip netns exec $NS nft add element inet kids svc_youtube_dev "{ 192.168.60.210 counter packets 2 bytes 800 }" 2>/dev/null
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1
M2=$(psql "SELECT used_min FROM service_usage u JOIN services s ON s.id=u.service_id
           WHERE u.child_id=$CID AND u.day=CURRENT_DATE AND s.name='youtube'")
[ "${M2:-0}" = "${M:-0}" ] && ok "a background trickle adds bytes but no active minute" || bad "idle traffic wrongly counted as active"

echo
echo "Many services in one pass, and a minute is a minute"
# The meter reads every counter in one listing and writes in one batch
# (2026-10-17). Two services at once must both land, a social one must give a
# social minute, and one child on YouTube from two devices in the same minute
# is charged ONE minute of YouTube (it used to be one per device).
SOC=$(psql "SELECT name FROM services WHERE metered AND category='social' ORDER BY name LIMIT 1")
psql "INSERT INTO service_ips(ip,service_id,seen) SELECT '203.0.113.66', id, now() FROM services WHERE name='$SOC'
      ON CONFLICT (ip,service_id) DO UPDATE SET seen=now();
      INSERT INTO devices(mac,label,child_id,reserved_ip,kind,category,is_active,last_seen)
      VALUES('cc:dd:ee:00:00:78','svc-meter-test-2',$CID,'192.168.60.211','tablet','personal',true,now())
      ON CONFLICT (mac) DO UPDATE SET child_id=$CID, reserved_ip='192.168.60.211'" >/dev/null
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1   # creates the social set
use(){ psql "SELECT COALESCE(bytes,0)||'/'||COALESCE(used_min,0) FROM service_usage u JOIN services s ON s.id=u.service_id
             WHERE u.child_id=$CID AND u.day=CURRENT_DATE AND s.name='$1'"; }
yb=$(use youtube); sm0=$(psql "SELECT COALESCE(sum(used_min),0) FROM category_usage WHERE child_id=$CID AND day=CURRENT_DATE AND category='social'")
ip netns exec $NS nft add element inet kids svc_youtube_dev "{ 192.168.60.210 counter packets 300 bytes 3000000 }" 2>/dev/null
ip netns exec $NS nft add element inet kids svc_youtube_dev "{ 192.168.60.211 counter packets 300 bytes 2000000 }" 2>/dev/null
ip netns exec $NS nft add element inet kids "svc_${SOC}_dev" "{ 192.168.60.210 counter packets 300 bytes 900000 }" 2>/dev/null
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1
ya=$(use youtube)
[ "$(( ${ya%/*} - ${yb%/*} ))" = 5000000 ] && ok "two devices' YouTube bytes both land (3 MB + 2 MB)" || bad "youtube bytes $yb -> $ya"
[ "$(( ${ya#*/} - ${yb#*/} ))" = 1 ] && ok "and one minute on two devices is ONE minute of YouTube" || bad "youtube minutes $yb -> $ya"
[ "$(use "$SOC" | cut -d/ -f2)" = 1 ] && ok "a second service in the same pass lands too ($SOC)" || bad "$SOC usage: '$(use "$SOC")'"
sm1=$(psql "SELECT COALESCE(sum(used_min),0) FROM category_usage WHERE child_id=$CID AND day=CURRENT_DATE AND category='social'")
[ "$(( sm1 - sm0 ))" = 1 ] && ok "and an active social service gives one social minute" || bad "social minutes $sm0 -> $sm1"
left=$(ip netns exec $NS nft -j list set inet kids svc_youtube_dev 2>/dev/null | grep -c '"bytes": [1-9]' || true)
[ "$left" = 0 ] && ok "every counter is reset after it is read" || bad "$left counter(s) left unreset"

echo; printf 'passed %d, failed %d\n' "$pass" "$fail"; [ "$fail" = 0 ]
