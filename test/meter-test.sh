#!/usr/bin/env bash
# Proves per-category active-time metering + budget enforcement, no hardware.
# Loads the real ruleset in a netns, injects synthetic per-device byte counters
# (standing in for real traffic), runs genkan-catmeter against that netns, and
# checks category_usage ticks and that a child over budget gets the category
# blocked (music/schoolwork untouched).
set -u
# A suite that cannot run its own tools must say so, not report green.
for _t in ip nft python3; do
  command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }
done
R="$(cd "$(dirname "$0")/.." && pwd)"
NS=metertest
pass=0; fail=0
ok(){ pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
# ITS OWN DATABASE, exported so every script this suite calls (the meters,
# and the kidnet the meter calls in turn) uses it. Throwaway children in the
# household database were safer than borrowing a real one, but the meters act
# on EVERY child in the database they are pointed at.
DB="genkan_meter_test_$$"
case "$DB" in kids_network) echo "REFUSING: never the household database"; exit 1;; esac
export GENKAN_DB="$DB" GENKAN_DB_ROLE=postgres PG_CONTAINER=postgres GW_CONTAINER=genkan-test-no-such-container
psql(){ docker exec -i postgres psql -U postgres -d "$DB" -tAc "$1" </dev/null; }
cleanup(){ ip netns del $NS 2>/dev/null
  docker exec -i postgres psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1
  psql "DELETE FROM devices WHERE label='meter-test-dev'" >/dev/null
  # Everything this suite writes hangs off its own throwaway child, and
  # children cascades to time_ledger, category_state, category_usage and
  # category_budgets, so one delete takes it all.
  #
  # IT USED TO BORROW CHILD 1. Child 1 is a real child, and every run deleted
  # their category usage for the day, unblocked their gaming and video, and
  # rewrote their gaming budget (restored, after 2026-09-09 ate a real limit,
  # but still rewritten). Nothing here may touch a real child again.
  psql "DELETE FROM children WHERE name IN ('meter-test-kid','meter-test-kid2')" >/dev/null; }
trap cleanup EXIT
[ "$(id -u)" = 0 ] || { echo "run with sudo"; exit 1; }
cleanup
docker exec -i postgres psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 \
  || { echo "could not create a test database"; exit 1; }
docker exec -i postgres psql -U postgres -qc "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null 2>&1
out=$(bash "$R/config/db/load.sh" "$DB" postgres 2>&1)
case "$out" in *FAILED*) echo "the schema did not load:"; printf '%s\n' "$out" | grep FAILED; exit 1;; esac
psql "INSERT INTO children(name,age,policy_tier,kind,active) VALUES('meter-test-kid',10,'standard','child',true)
      ON CONFLICT (name) DO UPDATE SET active=true,kind='child',policy_tier='standard'" >/dev/null
TK=$(psql "SELECT id FROM children WHERE name='meter-test-kid'")
[[ "$TK" =~ ^[0-9]+$ ]] && [ "$TK" != 1 ] || { echo "could not create the throwaway child (got '$TK')"; exit 1; }

ip netns add $NS
ip netns exec $NS nft -f "$R/config/nftables/kids.nft"
# the throwaway child's device at .101, and a small gaming budget for the test
psql "INSERT INTO devices(child_id,label,reserved_ip,kind,is_active) VALUES($TK,'meter-test-dev','192.168.60.101','console',true) ON CONFLICT (reserved_ip) DO UPDATE SET child_id=$TK,is_active=true,label='meter-test-dev'" >/dev/null
psql "INSERT INTO category_budgets(child_id,category,daily_min) VALUES($TK,'gaming',3) ON CONFLICT (child_id,category) DO UPDATE SET daily_min=3" >/dev/null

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
meter(){ NFT_NS=$NS GAMING_THRESH=1000 VIDEO_THRESH=1000 ADGUARD_PASS="" bash "$R/bin/genkan-catmeter" >/dev/null 2>&1; }
inject(){ # <bytes> into gaming_dev for .101
  ip netns exec $NS nft add element inet kids gaming_dev "{ 192.168.60.101 counter packets 5 bytes $1 }" 2>/dev/null; }

echo "Per-category metering"
# minute 1: heavy gaming traffic -> +1 gaming minute
inject 500000; meter
u=$(psql "SELECT used_min FROM category_usage WHERE child_id=$TK AND category='gaming' AND day=CURRENT_DATE")
[ "$u" = 1 ] && ok "1 active minute counted for gaming" || bad "gaming minute (got '$u')"
# minute 2: idle (below threshold) -> no tick
inject 200; meter
u=$(psql "SELECT used_min FROM category_usage WHERE child_id=$TK AND category='gaming' AND day=CURRENT_DATE")
[ "$u" = 1 ] && ok "idle minute does NOT count" || bad "idle wrongly counted (got '$u')"
# minutes 3-4: heavy again -> reach budget of 3, then block
inject 500000; meter
inject 500000; meter
u=$(psql "SELECT used_min FROM category_usage WHERE child_id=$TK AND category='gaming' AND day=CURRENT_DATE")
blk=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='gaming'")
[ "$u" -ge 3 ] && ok "reached the gaming budget ($u/3 min)" || bad "usage short (got '$u')"
[ "$blk" = t ] && ok "gaming BLOCKED at budget (set_by over-budget)" || bad "gaming not blocked (blk='$blk')"
setby=$(psql "SELECT set_by FROM category_state WHERE child_id=$TK AND category='gaming'")
[ "$setby" = "over-budget" ] && ok "block reason is over-budget" || bad "reason '$setby'"
# video never touched
vblk=$(psql "SELECT coalesce(blocked,false) FROM category_state WHERE child_id=$TK AND category='video'")
[ "$vblk" != "t" ] && ok "video untouched (only gaming hit its budget)" || bad "video wrongly blocked"

# grant clears the over-budget gaming block and adds minutes FOR TODAY ONLY.
# It used to raise the standing budget, so "thirty more" became thirty more
# every day until somebody noticed.
KIDNAME=meter-test-kid
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/kidnet" grant "$KIDNAME" gaming 20 >/dev/null 2>&1
gblk=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='gaming'")
[ "$gblk" = f ] && ok "grant cleared the over-budget gaming block" || bad "grant did not unblock gaming (blk='$gblk')"
st=$(psql "SELECT daily_min||'/'||extra_min||'/'||today_min FROM category_budget_today WHERE child_id=$TK AND category='gaming'")
[ "$st" = "3/20/23" ] && ok "grant adds 20 minutes for today and leaves the standing budget at 3" \
                     || bad "standing/extra/today after grant: '$st', expected 3/20/23"
psql "UPDATE category_extra SET day=CURRENT_DATE-1 WHERE child_id=$TK" >/dev/null
st=$(psql "SELECT today_min FROM category_budget_today WHERE child_id=$TK AND category='gaming'")
[ "$st" = 3 ] && ok "tomorrow the grant is gone with nothing to undo" || bad "yesterday's grant still counts (today_min '$st')"
psql "DELETE FROM category_extra WHERE child_id=$TK" >/dev/null
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/kidnet" budget "$KIDNAME" video 45 >/dev/null 2>&1
st=$(psql "SELECT daily_min FROM category_budgets WHERE child_id=$TK AND category='video'")
[ "$st" = 45 ] && ok "genkan budget sets the standing daily limit" || bad "budget video: '$st'"
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/kidnet" budget "$KIDNAME" video none >/dev/null 2>&1
st=$(psql "SELECT count(*) FROM category_budgets WHERE child_id=$TK AND category='video'")
[ "$st" = 0 ] && ok "and 'none' removes it" || bad "budget none left $st rows"

# A category capped yesterday must open again today. Simulated by moving the
# a day with no usage yet: the block stays, today's count starts at nothing.
# 
psql "UPDATE category_budgets SET daily_min=3 WHERE child_id=$TK AND category='gaming'" >/dev/null
inject 500000; meter; inject 500000; meter; inject 500000; meter
blk=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='gaming'")
psql "DELETE FROM category_usage WHERE child_id=$TK AND category='gaming' AND day=CURRENT_DATE" >/dev/null
meter
blk2=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='gaming'")
[ "$blk" = t ] && [ "$blk2" = f ] && ok "an over-budget block LIFTS on the new day" \
                               || bad "capped yesterday, still capped today (before '$blk', after '$blk2')"
psql "UPDATE category_state SET blocked=true,set_by='agent' WHERE child_id=$TK AND category='gaming'" >/dev/null
meter
blk=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='gaming'")
[ "$blk" = t ] && ok "a parent's own gaming block is NOT lifted by it" || bad "lifted a parent's gaming block"
psql "UPDATE category_state SET blocked=false,set_by='reset' WHERE child_id=$TK AND category='gaming'" >/dev/null

# ---------------------------------------------------------------------------
# THE NEW DAY. A child cut for running out of time must get their budget back
# when the date rolls, without a parent typing anything and without passing a
# quiz. This is the half of the 2026-09-03 lift that did not work: the lift
# tests time_remaining.remaining_min > 0, time_remaining LEFT JOINs
# time_ledger, and nothing opened tomorrow's ledger row, so a cut child read as
# zero every morning and stayed cut. One child sat cut for three days and another for
# six before anyone noticed, because the dashboard showed the budget the whole
# time. The test therefore starts from the exact shape that bug leaves behind:
# blocked out-of-time, and NO ledger row for today.
echo
echo "The new day"
psql "INSERT INTO children(name,age,policy_tier,kind,active) VALUES('meter-test-kid',10,'standard','child',true)
      ON CONFLICT (name) DO UPDATE SET active=true,kind='child',policy_tier='standard'" >/dev/null
TK=$(psql "SELECT id FROM children WHERE name='meter-test-kid'")
psql "DELETE FROM time_ledger WHERE child_id=$TK AND day=CURRENT_DATE" >/dev/null
psql "INSERT INTO category_state(child_id,category,blocked,set_by) VALUES($TK,'internet',true,'out-of-time')
      ON CONFLICT (child_id,category) DO UPDATE SET blocked=true,set_by='out-of-time'" >/dev/null

pre=$(psql "SELECT remaining_min FROM time_remaining WHERE child_id=$TK")
[ "$pre" = 0 ] && ok "starts the way the bug leaves a child: no ledger row, reads as 0 min" \
                || bad "precondition wrong (remaining '$pre', expected 0)"

NFT_NS=$NS ADGUARD_PASS= bash "$R/bin/genkan-meter" >/dev/null 2>&1

bud=$(psql "SELECT budget_min FROM time_ledger WHERE child_id=$TK AND day=CURRENT_DATE")
[ "${bud:-0}" -gt 0 ] && ok "the meter opened today's ledger row (budget $bud min)" \
                      || bad "no ledger row for today, so the budget never resets (got '${bud:-none}')"
blk=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='internet'")
[ "$blk" = f ] && ok "the out-of-time block LIFTED on the new day, with nobody typing anything" \
               || bad "still cut off with a full budget showing (blocked='$blk')"
sb=$(psql "SELECT set_by FROM category_state WHERE child_id=$TK AND category='internet'")
[ "$sb" = "new-day" ] && ok "and it says new-day, so the audit reads true" || bad "set_by '$sb'"

# The other side of the same rule, and the one that matters more: a block a
# PARENT set is not a budget that ran out, and no new day may lift it.
# DECISIONS.md, "Bedtimes ran themselves".
psql "DELETE FROM time_ledger WHERE child_id=$TK AND day=CURRENT_DATE" >/dev/null
psql "UPDATE category_state SET blocked=true,set_by='agent' WHERE child_id=$TK AND category='internet'" >/dev/null
NFT_NS=$NS ADGUARD_PASS= bash "$R/bin/genkan-meter" >/dev/null 2>&1
blk=$(psql "SELECT blocked FROM category_state WHERE child_id=$TK AND category='internet'")
[ "$blk" = t ] && ok "a parent's own block SURVIVES the new day" \
               || bad "the new day lifted a parent's block, which it must never do"

# ---------------------------------------------------------------------------
# IDLE IS NOT SCREEN TIME. The whole-internet meter charged a minute whenever a
# device answered on the wifi, so on 2026-09-24 an iPad left idle from 08:30
# spent a child's 90 minutes and a 90 minute top-up by 11:31. It now charges only
# a device whose any_dev counter passed GENERAL_ACTIVE_BYTES this minute.
echo
echo "Idle is not screen time"
psql "UPDATE category_state SET blocked=false,set_by='reset' WHERE child_id=$TK AND category='internet'" >/dev/null
psql "INSERT INTO devices(child_id,label,reserved_ip,kind,is_active,category,active_at)
      VALUES($TK,'meter-test-dev','192.168.60.102','tablet',true,'personal',now())
      ON CONFLICT (reserved_ip) DO UPDATE SET child_id=$TK,is_active=true,label='meter-test-dev',category='personal',active_at=now()" >/dev/null
psql "UPDATE time_ledger SET budget_min=90,bonus_min=0,used_min=0 WHERE child_id=$TK AND day=CURRENT_DATE" >/dev/null
gmeter(){ NFT_NS=$NS ADGUARD_PASS= bash "$R/bin/genkan-meter" >/dev/null 2>&1; }
used(){ psql "SELECT used_min FROM time_ledger WHERE child_id=$TK AND day=CURRENT_DATE"; }
anyb(){ ip netns exec $NS nft add element inet kids any_dev "{ 192.168.60.102 counter packets 5 bytes $1 }" 2>/dev/null; }

gmeter
[ "$(used)" = 0 ] && ok "on the wifi and REACHABLE, but no traffic: no minute charged" \
                  || bad "charged for presence alone (used $(used))"
anyb 80000; gmeter
[ "$(used)" = 0 ] && ok "a background trickle (80 KB) is not charged" || bad "idle trickle charged (used $(used))"
anyb 3000000; gmeter
[ "$(used)" = 1 ] && ok "real use (3 MB in the minute) is charged one minute" || bad "real use not charged (used $(used))"
gmeter
[ "$(used)" = 1 ] && ok "the counter resets, so the next quiet minute is free" || bad "counter did not reset (used $(used))"
n=$(ip netns exec $NS nft list chain inet kids metering | grep -c 'update @any_dev')
[ "$n" = 2 ] && ok "the counting rules are not stacked after four ticks ($n)" || bad "any_dev rules: $n, expected 2"
n=$(ip netns exec $NS nft list chain inet kids metering | grep -c 'update @download_dev')
NFT_NS=$NS GAMING_THRESH=1000 VIDEO_THRESH=1000 ADGUARD_PASS="" bash "$R/bin/genkan-catmeter" >/dev/null 2>&1
m=$(ip netns exec $NS nft list chain inet kids metering | grep -c 'update @download_dev')
[ "$n" = 1 ] && [ "$m" = 1 ] && ok "genkan-catmeter no longer re-adds its download rule every tick" \
                              || bad "download_dev rules $n then $m, expected 1 and 1"

# ---------------------------------------------------------------------------
# SOCIAL IS COUNTED. The Family page offered a social limit that nothing could
# ever reach. Social minutes now come from the per-service meter: one minute
# per child per tick in which any social service was really used.
echo
echo "Social minutes are counted"
smeter(){ NFT_NS=$NS ADGUARD_PASS= bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1; }
svcb(){ ip netns exec $NS nft add element inet kids "svc_$1_dev" "{ 192.168.60.101 counter packets 5 bytes $2 }" 2>/dev/null; }
social(){ psql "SELECT COALESCE((SELECT used_min FROM category_usage WHERE child_id=$TK AND category='social' AND day=CURRENT_DATE),0)"; }
smeter   # builds the per-service sets in the namespace
svcb instagram 300000; svcb snapchat 300000; smeter
[ "$(social)" = 1 ] && ok "two social apps in one minute count as ONE social minute" \
                    || bad "social minutes after two apps in one minute: $(social), expected 1"
svcb instagram 2000; smeter
[ "$(social)" = 1 ] && ok "an idle social app (2 KB) is not a minute" || bad "idle social counted ($(social))"
svcb youtube 300000; smeter
[ "$(social)" = 1 ] && ok "YouTube is not social" || bad "YouTube counted as social ($(social))"
psql "INSERT INTO category_budgets(child_id,category,daily_min) VALUES($TK,'social',1)
      ON CONFLICT (child_id,category) DO UPDATE SET daily_min=1" >/dev/null
meter
blk=$(psql "SELECT blocked::text||'/'||set_by FROM category_state WHERE child_id=$TK AND category='social'")
[ "$blk" = "true/over-budget" ] && ok "a social limit can now actually be reached, and blocks social" \
                                || bad "social at its limit was not blocked (got '$blk')"
# TWO CHILDREN IN THE SAME MINUTE. psqll is docker exec -i, which reads stdin to
# the end. Called inside a loop that reads its devices from stdin, the first
# device's lookup swallowed every device after it, so when two children were
# online in the same minute only one of them was ever charged.
echo
echo "Two children in the same minute are both counted"
psql "INSERT INTO children(name,age,policy_tier,kind,active) VALUES('meter-test-kid2',10,'standard','child',true)
      ON CONFLICT (name) DO UPDATE SET active=true" >/dev/null
TK2=$(psql "SELECT id FROM children WHERE name='meter-test-kid2'")
psql "INSERT INTO devices(child_id,label,reserved_ip,kind,is_active,category) VALUES($TK2,'meter-test-dev','192.168.60.104','tablet',true,'personal')
      ON CONFLICT (reserved_ip) DO UPDATE SET child_id=$TK2,is_active=true,label='meter-test-dev'" >/dev/null
psql "DELETE FROM category_usage WHERE child_id IN ($TK,$TK2) AND category='video'" >/dev/null
for ip in 192.168.60.101 192.168.60.104; do
  ip netns exec $NS nft add element inet kids video_dev "{ $ip counter packets 5 bytes 500000 }" 2>/dev/null; done
meter
v1=$(psql "SELECT COALESCE((SELECT used_min FROM category_usage WHERE child_id=$TK AND category='video' AND day=CURRENT_DATE),0)")
v2=$(psql "SELECT COALESCE((SELECT used_min FROM category_usage WHERE child_id=$TK2 AND category='video' AND day=CURRENT_DATE),0)")
[ "$v1" = 1 ] && [ "$v2" = 1 ] && ok "the category meter charges both children, not only the first" \
                              || bad "two children watching: charged $v1 and $v2, expected 1 and 1"
NFT_NS=$NS ADGUARD_PASS= bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1
for ip in 192.168.60.101 192.168.60.104; do
  ip netns exec $NS nft add element inet kids svc_youtube_dev "{ $ip counter packets 5 bytes 300000 }" 2>/dev/null; done
NFT_NS=$NS ADGUARD_PASS= bash "$R/bin/genkan-servicemeter" >/dev/null 2>&1
n=$(psql "SELECT count(*) FROM service_usage su JOIN services s ON s.id=su.service_id
          WHERE s.name='youtube' AND su.child_id IN ($TK,$TK2) AND su.day=CURRENT_DATE AND su.used_min>0")
[ "$n" = 2 ] && ok "the service meter records both children too" || bad "service meter recorded $n of 2 children"

# ---------------------------------------------------------------------------
# UNLIMITED FOR TODAY. Every "unlimited for the rest of the day" a parent asked
# for needed the ledger, three budgets and a midnight timer done by hand.
echo
echo "Unlimited for the rest of today"
psql "INSERT INTO category_budgets(child_id,category,daily_min) VALUES($TK,'gaming',3)
      ON CONFLICT (child_id,category) DO UPDATE SET daily_min=3" >/dev/null
psql "INSERT INTO category_state(child_id,category,blocked,set_by) VALUES($TK,'internet',true,'out-of-time'),($TK,'gaming',true,'over-budget')
      ON CONFLICT (child_id,category) DO UPDATE SET blocked=true, set_by=EXCLUDED.set_by" >/dev/null
o=$(NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/kidnet" unlimited meter-test-kid 2>&1)
st=$(psql "SELECT (SELECT budget_min FROM time_ledger WHERE child_id=$TK AND day=CURRENT_DATE)||'/'||
                  (SELECT today_min FROM category_budget_today WHERE child_id=$TK AND category='gaming')")
[ "$st" = "999/1443" ] && ok "unlimited lifts today's general and category limits" || bad "after unlimited: '$st' ($o)"
st=$(psql "SELECT string_agg(category||'='||blocked,',' ORDER BY category) FROM category_state WHERE child_id=$TK AND category IN ('internet','gaming')")
[ "$st" = "gaming=false,internet=false" ] && ok "and takes off the out-of-time and over-budget blocks" || bad "blocks after unlimited: '$st'"
o=$(NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/kidnet" time meter-test-kid 2>&1)
case "$o" in *"no limit today"*) ok "genkan time says 'no limit today', not 'teen tier'";; *) bad "time said: $o";; esac
psql "UPDATE category_state SET blocked=true, set_by='bedtime' WHERE child_id=$TK AND category='internet'" >/dev/null
NFT_NS=$NS ADGUARD_PASS="" bash "$R/bin/kidnet" unlimited meter-test-kid >/dev/null 2>&1
st=$(psql "SELECT blocked::text||'/'||set_by FROM category_state WHERE child_id=$TK AND category='internet'")
[ "$st" = "true/bedtime" ] && ok "but it never lifts a bedtime" || bad "unlimited touched a bedtime: '$st'"

echo; printf 'passed %d, failed %d\n' "$pass" "$fail"; [ "$fail" = 0 ]
