#!/usr/bin/env bash
# genkan:summary=The genkan verbs no other suite ran: the slow lane, allow-sync and the rest, plus genkan-report.
#
# research/test-coverage-2026-10-17.md counted 19 of 52 `genkan` verbs that no
# suite had ever run, among them the slow lane and `allow-sync`, the one that
# keeps the help lines reachable for a child who is cut off. This runs each of
# them against a database of its own, as kids_agent with only the grants it
# has at home, and checks what each one actually changed.
#
# THE FIREWALL IS A STAND-IN. genkan reaches nft through `docker exec
# genkan-gw nft`, or NFT_DIRECT=1 and $NFT. Here $NFT is a small script that
# keeps each set in a file and applies a command line all or nothing, which is
# what real nft does with a batch: checked against real nft on 2026-10-17
# (a flush and an add on one command line, with the add failing, leaves the
# set as it was; the same two as separate commands leave it empty).
# getent is a stand-in too, so allow-sync never makes a real DNS lookup.
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, GW_CONTAINER names a
# container that does not exist, and nothing here runs as root.
#
#   test/verbs-test.sh        sudo not required. Needs docker, curl and python3.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_verbs_test_$$"
for _t in docker python3 curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }

# ---- the stand-ins ----------------------------------------------------------
mkdir -p "$WORK/bin" "$WORK/sets"
# nft: list set / flush set / add element / delete element, on files, and a
# command line with ';' in it applied all or nothing. An element must be an
# IPv4 address. $WORK/nft-down makes every call fail (no firewall loaded);
# $WORK/nft-fail-add makes any add fail (the gateway restarting mid-sync).
cat > "$WORK/bin/nft" <<'PY'
#!/usr/bin/env python3
import ipaddress, os, re, sys
W = os.environ["VT_WORK"]
open(f"{W}/nft.log", "a").write(" ".join(sys.argv[1:]) + "\n")
if os.path.exists(f"{W}/nft-down"): sys.exit(1)
def path(name): return f"{W}/sets/{name}"
def read(name):
    p = path(name)
    return [l for l in open(p).read().split()] if os.path.exists(p) else []
sets = {}
def get(name):
    if name not in sets: sets[name] = read(name)
    return sets[name]
def elems(text):
    out = [e.strip() for e in re.sub(r"[{}]", " ", text).replace(",", " ").split() if e.strip()]
    for e in out: ipaddress.IPv4Address(e)
    return out
line = " ".join(sys.argv[1:])
try:
    for cmd in [c.strip() for c in line.split(";") if c.strip()]:
        w = cmd.split(None, 4)
        if w[:2] == ["list", "set"]:
            print(f"table inet kids {{\n\tset {w[4]} {{\n\t\telements = {{ {', '.join(get(w[4]))} }}\n\t}}\n}}"); continue
        if w[:2] == ["flush", "set"]: sets[w[4]] = []; continue
        name, rest = cmd.split(None, 5)[4], cmd.split(None, 5)[5] if len(cmd.split(None, 5)) > 5 else ""
        if w[:2] == ["add", "element"]:
            if os.path.exists(f"{W}/nft-fail-add"): raise RuntimeError("add refused")
            s = get(name); s += [e for e in elems(rest) if e not in s]; continue
        if w[:2] == ["delete", "element"]:
            gone = elems(rest); s = get(name)
            if any(e not in s for e in gone): raise RuntimeError("no such element")
            sets[name] = [e for e in s if e not in gone]; continue
        raise RuntimeError("unknown: " + cmd)
except Exception as e:
    print(f"Error: {e}", file=sys.stderr); sys.exit(1)
for name, s in sets.items(): open(path(name), "w").write("\n".join(s) + ("\n" if s else ""))
PY
# getent ahostsv4 <domain>: a fixed address from the name, or nothing for a
# name listed in $WORK/unresolvable.
cat > "$WORK/bin/getent" <<'PY'
#!/usr/bin/env python3
import hashlib, os, sys
W = os.environ["VT_WORK"]
d = sys.argv[-1]
bad = open(f"{W}/unresolvable").read().split() if os.path.exists(f"{W}/unresolvable") else []
if d in bad or os.path.exists(f"{W}/resolve-nothing"): sys.exit(2)
h = hashlib.md5(d.encode()).digest()
print(f"198.18.{h[0]}.{h[1]}   STREAM {d}")
if h[2] % 3 == 0: print(f"127.0.0.1   STREAM {d}")      # a sinkhole answer, which allow-sync skips
PY
chmod +x "$WORK/bin/nft" "$WORK/bin/getent"
expected_ip(){ python3 -c "import hashlib,sys; h=hashlib.md5(sys.argv[1].encode()).digest(); print(f'198.18.{h[0]}.{h[1]}')" "$1"; }
setof(){ [ -f "$WORK/sets/$1" ] && sort "$WORK/sets/$1" | paste -sd, || echo ""; }

echo "== a database of its own =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
sql "ALTER DATABASE $DB SET timezone = 'Pacific/Auckland';" >/dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
# GENKAN_ROOT is the scratch folder, so no tool genkan starts can find the
# household's secrets.env. genkan-adguard-leases reads it when AdGuard's
# password is empty, and the first draft of this suite, which emptied the
# password, read the real AdGuard's reservations that way (reads only; checked).
G(){ VT_WORK="$WORK" PATH="$WORK/bin:$PATH" PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent GENKAN_ROOT="$WORK" \
       GW_CONTAINER=genkan-test-no-such-gateway NFT_DIRECT=1 NFT="$WORK/bin/nft" ADGUARD_PASS="${VT_AGH_PASS:-}" \
       ADGUARD_URL="${VT_AGH_URL:-http://127.0.0.1:9}" bash "$R/bin/genkan" "$@" 2>&1; }
sql "INSERT INTO children(name,age,kind,policy_tier) VALUES
       ('Moana',10,'child','young'),('Tui',14,'child','teen'),('Nana',70,'guest-adult','guest'),('Dad',45,'adult','adult');
     INSERT INTO devices(child_id,label,mac,reserved_ip,is_active)
       SELECT id, name||' tablet', ('02:00:00:aa:00:0'||id)::macaddr, ('192.168.60.'||(20+id))::inet, true FROM children;" >/dev/null
M=$(sql "SELECT id FROM children WHERE name='Moana'"); T=$(sql "SELECT id FROM children WHERE name='Tui'")
NANA=$(sql "SELECT id FROM children WHERE name='Nana'")
MIP=$(sql "SELECT host(reserved_ip) FROM devices WHERE child_id=$M")
[ -n "$M" ] && [ -n "$MIP" ] && ok "two children, a grandparent and a parent, each with a device" || { bad "could not seed: $M $MIP"; exit 1; }
: > "$WORK/sets/kids_block"; : > "$WORK/sets/kids_allow"
row(){ sql "SELECT blocked||'/'||speed||'/'||set_by FROM category_state WHERE child_id=$1 AND category='$2'"; }

echo "== 1. the slow lane =="
o=$(G slow Moana gaming)
[ "$(row $M gaming)" = "false/slow/agent" ] && grep -q "SLOW LANE" <<<"$o" && ok "slow Moana gaming: slowed, not cut" || bad "slow gaming: $(row $M gaming) / $o"
o=$(G slow Moana media)
[ "$(row $M video)|$(row $M social)" = "false/slow/agent|false/slow/agent" ] && ok "slow Moana media slows video and social together" || bad "slow media: $(row $M video) $(row $M social)"
o=$(G full Moana gaming)
[ "$(row $M gaming)" = "false/full/agent" ] && ok "full Moana gaming puts it back to full speed" || bad "full gaming: $(row $M gaming) / $o"
sql "INSERT INTO category_state(child_id,category,blocked,set_by) VALUES($M,'internet',true,'bedtime')
     ON CONFLICT (child_id,category) DO UPDATE SET blocked=true, set_by='bedtime'" >/dev/null
echo "$MIP" > "$WORK/sets/kids_block"
o=$(G slow Moana internet)
[ "$(row $M internet)" = "false/slow/agent" ] && ! grep -qx "$MIP" "$WORK/sets/kids_block" \
  && ok "slow for the whole internet lifts a cut at once, in the database and the firewall (a parent's choice)" \
  || bad "slow internet: $(row $M internet), block set: $(setof kids_block) / $o"
o=$(G slow kids video)
[ "$(row $M video)|$(row $T video)" = "false/slow/agent|false/slow/agent" ] && [ -z "$(row $NANA video)" ] \
  && ok "slow kids video reaches both children and not their grandmother" || bad "slow kids: $(row $M video) $(row $T video) nana '$(row $NANA video)'"
n0=$(sql "SELECT count(*) FROM category_state")
for args in "Moana tiktok" "Moana gaming;drop" "Nobody gaming" "Moana' gaming"; do
  o=$(G slow $args); [ "$(sql "SELECT count(*) FROM category_state")" = "$n0" ] || bad "slow $args changed something: $o"
done
grep -q "unknown kid" <<<"$(G slow Nobody gaming)" && grep -q "slow lane is for" <<<"$(G slow Moana tiktok)" \
  && ok "an unknown child or an unknown category is refused, with words, and changes nothing" || bad "refusals: $(G slow Moana tiktok)"
[ "$(sql "SELECT count(*) FROM block_events WHERE target_ref LIKE 'Moana:%'")" -ge 4 ] && ok "every slow lane change is in the audit trail" \
  || bad "audit rows: $(sql "SELECT count(*) FROM block_events WHERE target_ref LIKE 'Moana:%'")"

echo "== 2. how slow, and what running out does =="
o=$(G slow-rate); grep -Eq "runs at [0-9]+ kbit/s" <<<"$o" && ok "slow-rate on its own says the current rate ($o)" || bad "slow-rate: $o"
o=$(G slow-rate 256)
[ "$(sql "SELECT rate_kbit FROM slow_settings")" = 256 ] && ok "slow-rate 256 sets it" || bad "slow-rate 256: $o"
for v in 31 10000 abc "256;" ""; do [ -z "$v" ] && continue; G slow-rate "$v" >/dev/null; done
[ "$(sql "SELECT rate_kbit FROM slow_settings")" = 256 ] && ok "31, 10000, abc and '256;' are all refused" || bad "rate now $(sql "SELECT rate_kbit FROM slow_settings")"
o=$(G slow-timeout slow)
[ "$(sql "SELECT on_timeout FROM slow_settings")" = slow ] && grep -q "SLOW LANE instead" <<<"$o" && ok "slow-timeout slow: running out of time slows instead of cutting" || bad "slow-timeout slow: $o"
grep -q "the slope" <<<"$(G slow-timeout)" && ok "slow-timeout on its own says which" || bad "slow-timeout status: $(G slow-timeout)"
o=$(G slow-timeout cut); [ "$(sql "SELECT on_timeout FROM slow_settings")" = cut ] && ok "slow-timeout cut puts the cliff back" || bad "slow-timeout cut: $o"
o=$(G slow-timeout sideways); [ "$(sql "SELECT on_timeout FROM slow_settings")" = cut ] && grep -q usage <<<"$o" && ok "anything else is refused" || bad "slow-timeout sideways: $o"
o=$(G slow-status)
grep -q "256 kbit/s" <<<"$o" && grep -q "Moana: .*video" <<<"$o" && ok "slow-status gives the rate and who is in the lane" || bad "slow-status: $o"
sql "UPDATE category_state SET speed='full'" >/dev/null
o=$(G slow-status)
grep -q "nobody is in the slow lane" <<<"$o" && ok "and says so when nobody is" || bad "slow-status with nobody slowed: $o"
[ "$(sql "SELECT count(*) FROM block_events WHERE target_ref IN ('slow-rate','slow-timeout')")" -ge 3 ] && ok "rate and timeout changes are audited" \
  || bad "household audit: $(sql "SELECT count(*) FROM block_events WHERE target_ref IN ('slow-rate','slow-timeout')")"

echo "== 3. allow-sync: the help lines reachable through a cut =="
domains=$(sql "SELECT domain FROM always_allow WHERE scope IN ('safety','learn') ORDER BY domain")
nd=$(wc -l <<<"$domains")
sql "INSERT INTO always_allow(domain,scope,note) VALUES ('not-on-the-net.example','search','a search host')" >/dev/null 2>&1
want=$(for d in $domains; do expected_ip "$d"; done | sort -u | paste -sd,)
o=$(G allow-sync)
[ "$(setof kids_allow)" = "$want" ] && ok "allow-sync puts every safety and reading-list address in the set ($nd names)" \
  || bad "allow-sync set: $(setof kids_allow | cut -c1-120) / $o"
! grep -q "^127\." "$WORK/sets/kids_allow" && ok "and leaves a sinkhole answer (127.x) out" || bad "a 127 address got in"
! grep -qx "$(expected_ip not-on-the-net.example)" "$WORK/sets/kids_allow" && ok "a search host is not part of the safety net" || bad "search host in the set"
before=$(setof kids_allow)
first=$(head -1 <<<"$domains"); echo "$first" > "$WORK/unresolvable"
o=$(G allow-sync)
grep -q "did not resolve: $first" <<<"$o" && ! grep -qx "$(expected_ip "$first")" "$WORK/sets/kids_allow" && [ -n "$(setof kids_allow)" ] \
  && ok "one name not resolving is reported, and the rest stay" || bad "one unresolvable: $o"
rm -f "$WORK/unresolvable"; G allow-sync >/dev/null; before=$(setof kids_allow)
touch "$WORK/resolve-nothing"
o=$(G allow-sync); rc=$?
[ "$(setof kids_allow)" = "$before" ] && grep -q "keeping the existing safety net" <<<"$o" \
  && ok "a resolver that answers nothing leaves the safety net as it was" || bad "resolve nothing: rc $rc, $(setof kids_allow | cut -c1-60) / $o"
rm -f "$WORK/resolve-nothing"
touch "$WORK/nft-fail-add"
o=$(G allow-sync)
rm -f "$WORK/nft-fail-add"
[ "$(setof kids_allow)" = "$before" ] && ok "a firewall that refuses the new addresses leaves the old ones in place, never an empty safety net" \
  || bad "add refused mid-sync: the set is now '$(setof kids_allow | cut -c1-60)' ($o)"
touch "$WORK/nft-down"
o=$(G allow-sync); rc=$?
rm -f "$WORK/nft-down"
[ "$rc" = 0 ] && grep -q "firewall not loaded" <<<"$o" && ok "with no firewall loaded it says so and does nothing" || bad "no firewall: rc $rc $o"
grep -q "198.18" <<<"$(G allow-status)" && ok "allow-status lists the addresses in the set" || bad "allow-status: $(G allow-status | head -c 120)"

echo "== 4. the rest of the verbs nothing ran =="
# study mode: gaming, video and social off together, and back on.
o=$(G study on Moana)
[ "$(sql "SELECT string_agg(category||'='||blocked,',' ORDER BY category) FROM category_state WHERE child_id=$M AND category IN ('gaming','video','social')")" = "gaming=true,social=true,video=true" ] \
  && grep -q "STUDY MODE on" <<<"$o" && ok "study on Moana: gaming, video and social off" || bad "study on: $o"
o=$(G study off Moana)
[ "$(sql "SELECT count(*) FROM category_state WHERE child_id=$M AND category IN ('gaming','video','social') AND blocked")" = 0 ] \
  && ok "study off Moana: all three back" || bad "study off: $o"
grep -q "usage" <<<"$(G study maybe Moana)" && ok "study needs on or off" || bad "study maybe"
# status: who has what off or slowed.
G game off Tui >/dev/null; G slow Moana video >/dev/null
o=$(G status)
grep -q "Tui: gaming" <<<"$o" && grep -q "Moana: video (slow)" <<<"$o" && ok "status: Tui's gaming off, Moana's video slowed" || bad "status: $o"
G game on Tui >/dev/null; G full Moana video >/dev/null; G on Moana >/dev/null
sql "UPDATE category_state SET blocked=false, speed='full'" >/dev/null
o=$(G status); grep -q "clean" <<<"$o" && ok "and says so when nothing is off" || bad "status with nothing off: '$o'"
# leases, devices, unassigned.
sql "INSERT INTO dhcp_leases(ip,mac,hostname,active,starts) VALUES ('192.168.60.150','02:00:00:bb:00:01','mystery-phone',true,now());
     INSERT INTO devices(mac,hostname,reserved_ip,kind,category,is_active,last_seen)
       VALUES ('02:00:00:bb:00:01','mystery-phone','192.168.60.150','phone','personal',true,now());
     INSERT INTO devices(mac,hostname,label,kind,category,is_active) VALUES ('02:00:00:bb:00:02','lock','Front door','iot','iot',true);" >/dev/null
grep -q "192.168.60.150  mystery-phone" <<<"$(G leases)" && ok "leases lists the island's active leases" || bad "leases: $(G leases)"
o=$(G devices)
grep -q "Moana tablet  \[Moana\]  $MIP" <<<"$o" && grep -q "mystery-phone" <<<"$o" && ok "devices lists each device, its owner and address" || bad "devices: $o"
o=$(G unassigned)
grep -q "mystery-phone  192.168.60.150" <<<"$o" && ! grep -q "lock\|Front door" <<<"$o" && ok "unassigned lists the phone nobody owns, and not the smart lock" || bad "unassigned: $o"
sql "UPDATE devices SET child_id=$T WHERE hostname='mystery-phone'" >/dev/null
o=$(G unassigned); grep -q "none" <<<"$o" && ok "and says so when every device has an owner" || bad "unassigned with none: '$o'"
# claims and unclaimed.
sql "UPDATE devices SET claim_pending=true WHERE hostname='mystery-phone'" >/dev/null
sql "INSERT INTO device_claims(mac,ip,child_id,hostname,outcome) VALUES ('02:00:00:bb:00:01','192.168.60.150',$T,'mystery-phone','claimed')" >/dev/null
o=$(G claims); grep -q "mystery-phone  said to be Tui  192.168.60.150" <<<"$o" && ok "claims lists a device a child has said is theirs" || bad "claims: $o"
sql "UPDATE devices SET claim_pending=false" >/dev/null
o=$(G claims); grep -q "nothing waiting" <<<"$o" && ok "and says so when nothing is waiting" || bad "claims with none: '$o'"
sql "UPDATE devices SET child_id=NULL WHERE hostname='mystery-phone'" >/dev/null
o=$(G unclaimed); grep -q "mystery-phone  192.168.60.150" <<<"$o" && ok "unclaimed lists the phone on the wire that nobody has claimed" || bad "unclaimed: $o"
sql "UPDATE devices SET child_id=$T WHERE hostname='mystery-phone'" >/dev/null
o=$(G unclaimed); grep -q "belongs to somebody" <<<"$o" && ok "and says so when every personal device belongs to somebody" || bad "unclaimed with none: '$o'"

# A stand-in AdGuard, for reserve and forget. Without ADGUARD_URL and a
# password, genkan-adguard-leases reads the household's secrets.env and talks
# to the REAL AdGuard: never let it get that far from a test.
AGP=$(( 43000 + $$ % 9000 ))
cat > "$WORK/agh.py" <<'PY'
import http.server, json, sys
W, port = sys.argv[1], int(sys.argv[2])
static = [{"mac": "02:00:00:bb:00:09", "ip": "192.168.60.99", "hostname": "old-thing"}]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, body=b"OK"):
        self.send_response(200); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path == "/control/dhcp/status":
            self.reply(json.dumps({"enabled": True, "v4": {"gateway_ip": "192.168.60.1", "subnet_mask": "255.255.255.0",
                "range_start": "192.168.60.100", "range_end": "192.168.60.200"}, "leases": [], "static_leases": static}).encode())
        else: self.send_response(404); self.end_headers()
    def do_POST(self):
        b = self.rfile.read(int(self.headers.get("content-length") or 0)).decode()
        open(f"{W}/agh.log", "a").write(self.path + " " + b + "\n")
        self.reply()
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
python3 -I "$WORK/agh.py" "$WORK" "$AGP" & AGHPID=$!
for _ in $(seq 1 30); do curl -s -o /dev/null "http://127.0.0.1:$AGP/control/dhcp/status" && break; sleep 0.2; done
GA(){ VT_AGH_URL="http://127.0.0.1:$AGP" VT_AGH_PASS=verbs-test-not-a-password G "$@"; }
# The guard in genkan-adguard-leases itself: pointed at this database with no
# password, it must refuse rather than load the household's secrets.env. --list
# only reads, so even a regression here could change nothing.
o=$(PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent ADGUARD_PASS="" ADGUARD_URL="http://127.0.0.1:9" \
      bash "$R/bin/genkan-adguard-leases" --list 2>&1)
grep -q "password is not set" <<<"$o" && ok "the AdGuard tools never borrow the household's password for a test database" \
  || bad "genkan-adguard-leases with a test database and no password: $(head -2 <<<"$o")"
o=$(GA reserve --list)
grep -q "02:00:00:bb:00:09" <<<"$o" && [ "$(grep -c ':' <<<"$o")" = 1 ] \
  && ok "reserve talks to the stand-in AdGuard, never the household's" || { bad "reserve reached some other AdGuard: $(head -3 <<<"$o")"; exit 1; }
o=$(GA reserve --list); grep -q "192.168.60.99 .*02:00:00:bb:00:09" <<<"$o" && ok "reserve --list shows what AdGuard is pinning" || bad "reserve --list: $o"
o=$(GA reserve --dry-run); rc=$?
[ "$rc" = 0 ] && [ ! -s "$WORK/agh.log" ] && ok "reserve --dry-run reads AdGuard and sends it nothing" || bad "reserve --dry-run: rc $rc $o / $(cat "$WORK/agh.log" 2>/dev/null)"
# forget: refuses a named or owned device, forgets a stranger, and tombstones it.
o=$(GA forget "02:00:00:bb:00:01")
[ "$(sql "SELECT count(*) FROM devices WHERE mac='02:00:00:bb:00:01'")" = 1 ] && grep -q "not forgotten by accident" <<<"$o" \
  && ok "forget refuses a device somebody owns" || bad "forget owned: $o"
sql "INSERT INTO devices(mac,hostname,reserved_ip,is_active) VALUES ('02:00:00:bb:00:09','old-thing','192.168.60.99',false)" >/dev/null
o=$(GA forget 192.168.60.99)
[ "$(sql "SELECT count(*) FROM devices WHERE mac='02:00:00:bb:00:09'")" = 0 ] \
  && [ "$(sql "SELECT count(*) FROM forgotten_devices WHERE mac='02:00:00:bb:00:09'")" = 1 ] \
  && grep -q "remove_static_lease.*02:00:00:bb:00:09" "$WORK/agh.log" \
  && ok "forget by address deletes a stranger, remembers its MAC, and frees its reservation" || bad "forget stranger: $o / $(cat "$WORK/agh.log" 2>/dev/null)"
o=$(GA forget "02:00:00:bb:00:01" --force)
[ "$(sql "SELECT count(*) FROM devices WHERE mac='02:00:00:bb:00:01'")" = 0 ] && ok "forget --force forgets an owned device when a parent is sure" || bad "forget --force: $o"
o=$(GA forget "02:00:00:bb:00:77"); grep -q "no device here" <<<"$o" && ok "forget an unknown device says so" || bad "forget unknown: $o"
o=$(GA forget "x'; DELETE FROM devices; --"); [ "$(sql "SELECT count(*) FROM devices")" -gt 2 ] && ok "and a quote in the address is refused" || bad "forget injection: $o"
kill "$AGHPID" 2>/dev/null; wait "$AGHPID" 2>/dev/null

# schedule and iot hand straight to their own tools.
o=$(G schedule set Moana school 20:00 07:00)
[ "$(sql "SELECT count(*) FROM schedules WHERE child_id=$M")" -ge 1 ] && ok "schedule set passes through to genkan-schedule" || bad "schedule set: $o"
grep -q "Moana" <<<"$(G schedule show Moana)" && ok "schedule show passes through too" || bad "schedule show: $(G schedule show Moana | head -3)"
o=$(G iot status); grep -q "^mode: " <<<"$o" && ok "iot status passes through to genkan-iot-policy" || bad "iot status: $(head -3 <<<"$o")"

# ap-check against a stand-in gateway: docker answers for genkan-vt-gw, and
# hands everything else (the database) to the real docker.
REAL_DOCKER=$(command -v docker)
cat > "$WORK/bin/docker" <<EOF
#!/usr/bin/env bash
if [ "\$1" = exec ] && [ "\$2" = genkan-vt-gw ]; then
  shift 2
  case "\$1" in
    ip)      echo "3: kids0    inet 192.168.60.1/24 brd 192.168.60.255 scope global kids0";;
    timeout) if [ -f "$WORK/rogue" ]; then echo "IP 192.168.60.99.67 > 255.255.255.255.68: UDP, length 300"; exit 0; fi; sleep 0.2; exit 124;;
    ping)    grep -qx "\${@: -1}" "$WORK/answers" 2>/dev/null;;
    *)       exit 1;;
  esac
  exit
fi
exec "$REAL_DOCKER" "\$@"
EOF
chmod +x "$WORK/bin/docker"
GW_ACK(){ VT_WORK="$WORK" PATH="$WORK/bin:$PATH" PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent GENKAN_ROOT="$WORK" \
           GW_CONTAINER="$1" ADGUARD_PASS="" bash "$R/bin/genkan" ap-check 2>&1; }
o=$(GW_ACK genkan-test-no-such-gateway); rc=$?
[ "$rc" != 0 ] && grep -q "island is not up" <<<"$o" && ok "ap-check with no island says so, and fails" || bad "ap-check, no island: rc $rc $o"
o=$(GW_ACK genkan-vt-gw); rc=$?
grep -q "FAIL  no access point is filed" <<<"$o" && grep -q "OK    nothing else is serving DHCP" <<<"$o" && [ "$rc" != 0 ] \
  && ok "ap-check: a quiet wire, but no access point filed as infrastructure is a FAIL" || bad "ap-check, no AP: rc $rc $o"
sql "INSERT INTO devices(mac,label,kind,category,reserved_ip,is_active) VALUES ('02:00:00:cc:00:01','Kids AP','ap','infra','192.168.60.2',true)" >/dev/null
echo 192.168.60.2 > "$WORK/answers"
o=$(GW_ACK genkan-vt-gw); rc=$?
[ "$rc" = 0 ] && grep -q "Kids AP answers at 192.168.60.2" <<<"$o" && grep -q "Everything this can check is in order" <<<"$o" \
  && ok "ap-check: access point filed and answering, a lease held, everything in order" || bad "ap-check, all good: rc $rc $o"
touch "$WORK/rogue"
o=$(GW_ACK genkan-vt-gw); rc=$?
[ "$rc" != 0 ] && grep -q "FAIL  something else is serving DHCP or DNS" <<<"$o" && grep -q "heard: IP 192.168.60.99.67" <<<"$o" \
  && ok "ap-check: a second DHCP server on the wire is a FAIL, with what was heard" || bad "ap-check, rogue: rc $rc $o"
rm -f "$WORK/rogue" "$WORK/bin/docker"

echo "== 5. genkan-report: one child's week, every number known =="
RP(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE=kids_agent bash "$R/bin/genkan-report" "$@" 2>&1; }
MD=$(sql "SELECT id FROM devices WHERE child_id=$M"); TD=$(sql "SELECT id FROM devices WHERE child_id=$T")
# The week of Monday 28 September 2026. Moana: 90, 30 and 0 minutes metered;
# 45 minutes of gaming over two days; five lookups of one site, two of another,
# one blocked; an alert; a flagged domain; two quizzes; a chore a parent
# approved on the dashboard, a job the portal paid on trust, and a chore a
# parent credited with `genkan earn`. Written the way each path really writes.
sql "INSERT INTO time_ledger(child_id,day,budget_min,used_min) VALUES
       ($M,'2026-09-28',120,90),($M,'2026-09-30',120,30),($M,'2026-10-01',120,0),
       ($M,'2026-10-05',120,500)   -- the NEXT Monday, which must not count
     ON CONFLICT (child_id,day) DO UPDATE SET used_min=EXCLUDED.used_min;
     INSERT INTO category_usage(child_id,day,category,used_min) VALUES
       ($M,'2026-09-29','gaming',30),($M,'2026-10-02','gaming',15)
     ON CONFLICT DO NOTHING;
     INSERT INTO dns_log(ts,device_id,client_ip,domain,action)
       SELECT '2026-09-29 16:00+13'::timestamptz + (g||' minutes')::interval, $MD, '$MIP', 'www.nzgeo.example', 'allowed' FROM generate_series(1,5) g;
     INSERT INTO dns_log(ts,device_id,client_ip,domain,action) VALUES
       ('2026-09-30 17:00+13',$MD,'$MIP','scratch.example','allowed'),
       ('2026-09-30 17:05+13',$MD,'$MIP','scratch.example','allowed'),
       ('2026-09-30 17:10+13',$MD,'$MIP','blocked.example','blocked'),
       ('2026-10-05 09:00+13',$MD,'$MIP','next-week.example','allowed');
     INSERT INTO flag_domains(pattern,category,severity,note) VALUES ('scratch.example','test-flag','info','a test pattern');
     INSERT INTO alerts(ts,child_id,severity,category,detail) VALUES ('2026-10-01 20:15+13',$M,'warn','test-alert','looked something up late');
     INSERT INTO time_events(ts,child_id,minutes,kind,reason,by) VALUES
       ('2026-09-29 18:00+13',$M,10,'earn','quiz:times-tables','portal'),
       ('2026-10-02 18:00+13',$M,15,'earn','quiz:nz-geography','portal');" >/dev/null
for tk in "Dishes|30|true" "Feed the cat|10|false" "Mow the lawn|20|true"; do
  IFS='|' read -r tn tm ta <<<"$tk"
  sql "INSERT INTO tasks(name,minutes,needs_approval) VALUES ('$tn',$tm,$ta) ON CONFLICT DO NOTHING" >/dev/null
done
DISHES=$(sql "SELECT id FROM tasks WHERE name='Dishes'"); CAT=$(sql "SELECT id FROM tasks WHERE name='Feed the cat'")
sql "INSERT INTO earn_claims(ts,child_id,task_id,status,decided_by,decided_ts) VALUES
       ('2026-09-30 19:00+13',$M,$DISHES,'approved','dashboard','2026-09-30 19:30+13'),
       ('2026-10-01 07:00+13',$M,$CAT,'approved','trust','2026-10-01 07:00+13');
     INSERT INTO time_events(ts,child_id,minutes,kind,reason,by) VALUES
       ('2026-09-30 19:30+13',$M,30,'earn','task:Dishes','dashboard'),
       ('2026-10-01 07:00+13',$M,10,'earn','task:Feed the cat','portal'),
       ('2026-10-03 10:00+13',$M,20,'earn','task:Mow the lawn','agent');" >/dev/null
o=$(RP Moana 2026-09-30)
grep -Eq "Week Mon 28 Sept? to Sun 4 Oct 2026" <<<"$o" && ok "any date picks its Monday-to-Sunday week" || bad "week line: $(sed -n 2p <<<"$o")"
grep -q "2h 0m metered across 2 day(s); busiest day: Mon (90 min)" <<<"$o" && ok "time online: 120 minutes over two days, the next Monday left out" \
  || bad "time online: $(grep -A1 '^Time online' <<<"$o" | tail -1)"
grep -q "gaming: 45 min over 2 day(s)" <<<"$o" && ok "gaming: 45 minutes over two days" || bad "categories: $(grep -A2 '^Metered' <<<"$o" | tail -2)"
grep -A1 "^Top sites" <<<"$o" | grep -q "www.nzgeo.example  (5 lookups)" && grep -q "scratch.example  (2 lookups)" <<<"$o" \
  && ! grep -q "next-week.example" <<<"$o" && ok "top sites in order, counted, this week only" || bad "top sites: $(grep -A3 '^Top sites' <<<"$o")"
grep -q "declined 1 lookup" <<<"$o" && ok "and the one blocked lookup" || bad "blocked count"
grep -q "\[warn\] test-alert  looked something up late" <<<"$o" && grep -q "test-flag \[info\]  scratch.example  (2x, a test pattern)" <<<"$o" \
  && ok "worth a chat: the alert and the flagged domain" || bad "worth a chat: $(sed -n '/^Worth a chat/,/^$/p' <<<"$o")"
grep -q "quizzes passed: 2 (+25 min) on: nz-geography, times-tables" <<<"$o" && ok "quizzes: two, 25 minutes, by topic" || bad "quizzes: $(grep quizzes <<<"$o")"
earned=$(sed -n '/^Earned/,$p' <<<"$o")
grep -q "chore approved: Dishes  (+30 min, Wed)" <<<"$earned" && ok "the chore a parent approved is named once" || bad "approved chore: $earned"
grep -q "tasks credited by a parent: 1 (+20 min)" <<<"$earned" \
  && ok "and only the chore credited with genkan earn counts as credited by a parent (no double count)" \
  || bad "credited by a parent: $(grep 'credited by a parent' <<<"$earned" || echo none)"
grep -q "Feed the cat" <<<"$earned" && ! grep -q "chore approved: Feed the cat" <<<"$earned" \
  && ok "a job the portal paid on trust is listed, not as something a parent approved" || bad "trusted job: $(grep 'Feed the cat' <<<"$earned" || echo missing)"

echo "== 6. genkan-report: the edges =="
o=$(RP Moana 2026-09-14)
grep -q "no online time recorded this week" <<<"$o" && grep -q "nothing flagged this week" <<<"$o" && grep -q "no quizzes or chores" <<<"$o" \
  && ok "an empty week says so in every section" || bad "empty week: $o"
sql "INSERT INTO dns_log(ts,device_id,client_ip,domain,action) VALUES
       ('2026-09-29 10:10+13',$TD,'192.168.60.2','a.example','allowed'),('2026-09-29 10:40+13',$TD,'192.168.60.2','b.example','allowed'),
       ('2026-09-29 14:00+13',$TD,'192.168.60.2','c.example','allowed')" >/dev/null
grep -q "devices were active in about 2 hour-block(s)" <<<"$(RP Tui 2026-09-30)" && ok "a child with no metered minutes gets an estimate from lookups" \
  || bad "teen estimate: $(RP Tui 2026-09-30 | grep -A1 '^Time online')"
o=$(RP all 2026-09-30)
[ "$(grep -c '^GENKAN weekly digest' <<<"$o")" = "$(sql "SELECT count(*) FROM children WHERE kind='child'")" ] && grep -q "digest: Moana" <<<"$o" && grep -q "digest: Tui" <<<"$o" && ! grep -q "digest: Nana\|digest: Dad" <<<"$o" \
  && ok "all: one digest per child, and none for a grandparent or a parent" || bad "all: $(grep '^GENKAN' <<<"$o")"
grep -q "^Week " <<<"$(RP Moana last)" && grep -q "^Week " <<<"$(RP Moana)" && ok "last week and this week both run" || bad "last/this: $(RP Moana last | head -3)"
nkids=$(sql "SELECT count(*) FROM children")
o1=$(RP "Moana'; DROP TABLE children; --"); o2=$(RP Moana "2026-09-30'; --"); o3=$(RP Moana 2026-02-30); o4=$(RP Nobody)
grep -q "bad name" <<<"$o1" && grep -q "bad week" <<<"$o2" && grep -q "not a real date" <<<"$o3" && grep -q "unknown child" <<<"$o4" \
  && [ "$(sql "SELECT count(*) FROM children")" = "$nkids" ] && ok "a quote in a name or a week, an impossible date and an unknown child are all refused" \
  || bad "refusals: $o1 | $o2 | $o3 | $o4"
grep -q "permission denied" <<<"$(RP all 2026-09-30)" && bad "kids_agent is missing a grant the report needs" || ok "the whole report runs as kids_agent, read-only"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
