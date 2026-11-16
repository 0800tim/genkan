#!/usr/bin/env bash
# genkan:summary=Proves the device scan records what DHCP says, survives what a device says about itself, and keeps going.
#
# bin/genkan-devicescan runs every minute. It reads AdGuard's DHCP leases and
# turns them into rows in `devices`, which is how Genkan knows which address is
# which device, and so whose rules apply to it. A device's hostname is chosen
# by the device, so it is a child's input. This suite runs the real script
# against a stand-in AdGuard on loopback and a database of its own:
#
#   1. a new device gets one unassigned row; a known one keeps its owner
#   2. two leases for one device make one row; a forgotten device stays gone
#   3. a lease that moves drags the reservation with it
#   4. a hostname with a tab, a newline, a backslash or SQL in it is stored as
#      text, and every OTHER device in the same scan is still recorded
#   5. an address freed by one device and handed to another does not stop
#      the scan for everyone
#   6. AdGuard unreachable changes nothing and is not an error
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, its own AdGuard stand-in on
# 127.0.0.1, and a gateway container name that does not exist.
#
#   sudo not required. Needs docker, python3 and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_devscan_test_$$"
AGPORT=$(( 26000 + $$ % 9000 ))
for _t in docker python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
AGPID=""
cleanup(){ [ -n "$AGPID" ] && { kill "$AGPID" 2>/dev/null; wait "$AGPID" 2>/dev/null; }
           docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }

echo "== a database of its own, an AdGuard stand-in on :$AGPORT =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
ROLE=postgres
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 && ROLE=kids_agent
ok "schema loaded; the scan runs as $ROLE"
cat > "$WORK/ag.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        body = open(sys.argv[2], "rb").read()
        self.send_response(200); self.send_header("content-type", "application/json"); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
leases(){ python3 -c 'import json,sys; print(json.dumps({"leases":[{"mac":m,"ip":i,"hostname":h} for m,i,h in json.loads(sys.argv[1])],"static_leases":[]}))' "$1" > "$WORK/leases.json"; }
leases '[]'
python3 -I "$WORK/ag.py" "$AGPORT" "$WORK/leases.json" & AGPID=$!
sleep 0.5
scan(){ PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE="$ROLE" GW_CONTAINER=genkan-test-no-gw \
          ADGUARD_URL="http://127.0.0.1:${1:-$AGPORT}" ADGUARD_USER=admin ADGUARD_PASS=x bash "$R/bin/genkan-devicescan" 2>&1; }
dev(){ psql "SELECT COALESCE(host(reserved_ip),'-')||'|'||COALESCE(child_id::text,'-')||'|'||COALESCE(hostname,'-') FROM devices WHERE mac='$1'"; }

echo "== 1. new and known devices =="
leases '[["02:aa:00:00:00:01","192.168.60.50","kids-tablet"]]'
o=$(scan)
[ "$(dev 02:aa:00:00:00:01)" = "192.168.60.50|-|kids-tablet" ] && ok "a new device gets one row, unassigned, at its address" || bad "new device: '$(dev 02:aa:00:00:00:01)' ($o)"
psql "INSERT INTO children(name,age,kind) VALUES ('Kowhai',9,'child');
      UPDATE devices SET child_id=(SELECT id FROM children WHERE name='Kowhai') WHERE mac='02:aa:00:00:00:01'" >/dev/null
leases '[["02:aa:00:00:00:01","192.168.60.50","renamed-tablet"]]'
scan >/dev/null
[ "$(dev 02:aa:00:00:00:01 | cut -d'|' -f2)" != - ] && [ "$(dev 02:aa:00:00:00:01 | cut -d'|' -f3)" = renamed-tablet ] \
  && ok "a known device keeps its owner, and its new name is taken" || bad "known device: '$(dev 02:aa:00:00:00:01)'"

echo "== 2. duplicates and forgotten devices =="
leases '[["02:aa:00:00:00:02","192.168.60.51","phone"],["02:aa:00:00:00:02","192.168.60.52","phone"]]'
o=$(scan)
[ "$(psql "SELECT count(*) FROM devices WHERE mac='02:aa:00:00:00:02'")" = 1 ] && ok "two leases for one device make one row" || bad "duplicate leases: $o"
psql "INSERT INTO forgotten_devices(mac) VALUES ('02:aa:00:00:00:03')" >/dev/null
leases '[["02:aa:00:00:00:03","192.168.60.53","old-phone"]]'
scan >/dev/null
[ "$(psql "SELECT count(*) FROM devices WHERE mac='02:aa:00:00:00:03'")" = 0 ] && ok "a device a parent forgot is not recreated from its lease" || bad "a forgotten device came back"

echo "== 3. a lease that moves =="
leases '[["02:aa:00:00:00:01","192.168.60.70","renamed-tablet"]]'
scan >/dev/null
[ "$(dev 02:aa:00:00:00:01 | cut -d'|' -f1)" = 192.168.60.70 ] && ok "the reservation follows the device to its new address" || bad "after a move: '$(dev 02:aa:00:00:00:01)'"

echo "== 4. what a device says about itself =="
H1=$'tab\there'; H2=$'new\nline'; H3='back\slash\N'; H4="x'); DROP TABLE devices;--"
python3 -c 'import json,sys; print(json.dumps({"leases":[
  {"mac":"02:aa:00:00:01:01","ip":"192.168.60.81","hostname":sys.argv[1]},
  {"mac":"02:aa:00:00:01:02","ip":"192.168.60.82","hostname":sys.argv[2]},
  {"mac":"02:aa:00:00:01:03","ip":"192.168.60.83","hostname":sys.argv[3]},
  {"mac":"02:aa:00:00:01:04","ip":"192.168.60.84","hostname":sys.argv[4]},
  {"mac":"02:aa:00:00:01:05","ip":"192.168.60.85","hostname":"plain-laptop"}],"static_leases":[]}))' "$H1" "$H2" "$H3" "$H4" > "$WORK/leases.json"
o=$(scan)
n=$(psql "SELECT count(*) FROM devices WHERE mac::text LIKE '02:aa:00:00:01:%'")
[ "$n" = 5 ] && ok "a scan with hostile hostnames still records all five devices" || bad "hostile hostnames: $n of 5 recorded ($o)"
[ "$(psql "SELECT to_regclass('devices') IS NOT NULL")" = t ] && ok "SQL in a hostname is just a name" || bad "the devices table is gone"
ctl=$(psql "SELECT count(*) FROM devices WHERE hostname ~ '[[:cntrl:]]'")
[ "$ctl" = 0 ] && ok "no stored hostname carries a tab, a newline or another control character" || bad "$ctl hostname(s) kept control characters"

echo "== 5. an address handed on =="
# 02:...:02 holds .51 or .52 from section 2. It leaves; its address is given to
# a newcomer. The old row still names that address.
held=$(dev 02:aa:00:00:00:02 | cut -d'|' -f1)
leases "[[\"02:aa:00:00:02:01\",\"$held\",\"newcomer\"],[\"02:aa:00:00:00:01\",\"192.168.60.70\",\"renamed-tablet\"]]"
o=$(scan); rc=$?
[ "$(dev 02:aa:00:00:02:01 | cut -d'|' -f1)" = "$held" ] && ok "the newcomer gets the address it was given ($held)" || bad "newcomer: '$(dev 02:aa:00:00:02:01)' rc=$rc ($o)"
[ "$(dev 02:aa:00:00:00:02 | cut -d'|' -f1)" != "$held" ] && ok "and the device that left no longer claims it" || bad "two rows claim $held"
# The newcomer's lease is still there a minute later, as it would be.
leases "[[\"02:aa:00:00:02:01\",\"$held\",\"newcomer\"],[\"02:aa:00:00:03:01\",\"192.168.60.90\",\"after\"]]"
scan >/dev/null
[ "$(psql "SELECT count(*) FROM devices WHERE mac='02:aa:00:00:03:01'")" = 1 ] && ok "and the next scan, with that lease still out, records a new device" || bad "the scan stopped recording devices"

echo "== 6. AdGuard unreachable =="
before=$(psql "SELECT count(*)||'/'||max(last_seen) FROM devices")
o=$(scan 1); rc=$?
[ "$rc" = 0 ] && [ "$(psql "SELECT count(*)||'/'||max(last_seen) FROM devices")" = "$before" ] \
  && ok "no AdGuard: exit 0, nothing changed" || bad "unreachable AdGuard: rc=$rc ($o)"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
