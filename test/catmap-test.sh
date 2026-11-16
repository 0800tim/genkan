#!/usr/bin/env bash
# genkan:summary=Proves the address learners tag only what they should: catmap's ambiguity guard, the CDN front doors, and servicemap's suffixes.
#
# bin/genkan-catmap learns which addresses are gaming, video and the rest from
# AdGuard's answers, and the meter charges a child's minutes by those
# addresses. Its first version tagged a shared Google edge as video, and the
# live chart showed the whole house watching video all day. The guards it grew
# were never tested until 2026-10-21. This feeds both learners a query log
# from a stand-in AdGuard on loopback and checks the database after:
#
#   catmap
#   1. an address that only ever answered for one category is tagged with it
#   2. one that also answered for a name with no category is not, and a tag
#      a previous run gave it is withdrawn
#   3. one that answered for two categories is not tagged
#   4. a CDN's bare front door (googlevideo.com) never teaches an address;
#      its subdomains do
#   5. a blocked answer (0.0.0.0), a rewrite to a private address and a
#      reserved one are never tagged
#   6. a download CDN beneath a gaming domain is download, not gaming
#   7. every page of the log is read, by following AdGuard's older_than
#   8. AdGuard down: nothing changes, it says so, and the timer is not failed
#      (and its journal line counts what it tagged and withheld, which it
#      did not until 2026-10-21)
#   servicemap
#   9. an address is tagged with the service whose domain is the longest
#      suffix of the name asked
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, run as kids_agent with
# the grants it has at home, and a stand-in AdGuard on a loopback port.
#
#   sudo not required. Needs docker, python3, curl and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_catmap_test_$$"
AP=$(( 24000 + $$ % 8000 ))
for _t in docker python3 curl; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d); APID=""
cleanup(){
  [ -n "$APID" ] && { kill "$APID" 2>/dev/null; wait "$APID" 2>/dev/null; }
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== a database of its own, and a stand-in AdGuard =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -n 5; echo "schema load failed"; exit 1; }
ROLE=postgres
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 && ROLE=kids_agent
# Invented domains, so the result depends on nothing the seed happens to hold,
# plus googlevideo.com, whose front door rule is written into catmap itself.
sql "INSERT INTO category_domains(category,domain)
       SELECT c, d FROM (VALUES ('video','vidtest.example'),('gaming','gametest.example'),
                                ('download','cdn.gametest.example'),('social','socialtest.example'),
                                ('video','googlevideo.com')) v(c,d)
        WHERE NOT EXISTS (SELECT 1 FROM category_domains x WHERE x.domain=v.d);
     INSERT INTO services(name,label,category) VALUES ('tubetest','TubeTest','video'),('tubetestkids','TubeTest Kids','video');
     INSERT INTO service_domains(service_id,domain) SELECT id,'tubetest.example' FROM services WHERE name='tubetest';
     INSERT INTO service_domains(service_id,domain) SELECT id,'kids.tubetest.example' FROM services WHERE name='tubetestkids';" >/dev/null
# A tag from an earlier run, for an address that turns out to be shared.
sql "INSERT INTO category_ips(ip,category,seen) VALUES ('45.33.20.2','video',now())" >/dev/null

# The log, newest page first, as AdGuard's /control/querylog serves it. The
# addresses are ordinary public ones and are never contacted.
cat > "$WORK/log.json" <<'JSON'
[
 [
  {"question":{"name":"r3.vidtest.example"},"answer":[{"type":"A","value":"45.33.20.1"}]},
  {"question":{"name":"r4.vidtest.example."},"answer":[{"type":"A","value":"45.33.20.2"}]},
  {"question":{"name":"mail.unlisted.example"},"answer":[{"type":"A","value":"45.33.20.2"}]},
  {"question":{"name":"play.gametest.example"},"answer":[{"type":"A","value":"45.33.20.3"}]},
  {"question":{"name":"r5.vidtest.example"},"answer":[{"type":"A","value":"45.33.20.3"}]},
  {"question":{"name":"googlevideo.com"},"answer":[{"type":"A","value":"45.33.20.4"}]},
  {"question":{"name":"rr1---sn-test.googlevideo.com"},"answer":[{"type":"A","value":"45.33.20.5"}]},
  {"question":{"name":"blocked.socialtest.example"},"answer":[{"type":"A","value":"0.0.0.0"}]},
  {"question":{"name":"rewritten.socialtest.example"},"answer":[{"type":"A","value":"10.77.0.1"}]},
  {"question":{"name":"odd.socialtest.example"},"answer":[{"type":"A","value":"240.0.0.9"}]},
  {"question":{"name":"v6.socialtest.example"},"answer":[{"type":"AAAA","value":"2600::1"}]},
  {"question":{"name":"dl.cdn.gametest.example"},"answer":[{"type":"A","value":"45.33.20.6"}]},
  {"question":{"name":"www.tubetest.example"},"answer":[{"type":"A","value":"45.33.30.1"}]},
  {"question":{"name":"app.kids.tubetest.example"},"answer":[{"type":"A","value":"45.33.30.2"}]}
 ],
 [
  {"question":{"name":"old.socialtest.example"},"answer":[{"type":"A","value":"45.33.20.7"}]}
 ]
]
JSON
cat > "$WORK/adguard.py" <<'PY'
import json, sys, base64, http.server, urllib.parse
pages = json.load(open(sys.argv[2]))
want = "Basic " + base64.b64encode(b"admin:catmap-test").decode()
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urllib.parse.urlparse(self.path); q = urllib.parse.parse_qs(u.query)
        if u.path != "/control/querylog" or self.headers.get("Authorization") != want:
            self.send_response(401); self.end_headers(); return
        # older_than names the page after it: "p0" is followed by page 1.
        i = int(q["older_than"][0][1:]) + 1 if "older_than" in q else 0
        body = {"data": pages[i] if i < len(pages) else [], "oldest": f"p{i}"}
        open(sys.argv[3], "a").write(f"{i}\n")
        b = json.dumps(body).encode()
        self.send_response(200); self.send_header("content-type", "application/json"); self.end_headers(); self.wfile.write(b)
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 -I "$WORK/adguard.py" "$AP" "$WORK/log.json" "$WORK/served" & APID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$AP/" && break; sleep 0.1; done
ok "a stand-in AdGuard on 127.0.0.1:$AP, and genkan-catmap runs as $ROLE"
run(){ GENKAN_DB="$DB" GENKAN_DB_ROLE="$ROLE" PG_CONTAINER="$PG" ADGUARD_URL="http://127.0.0.1:$AP" \
         ADGUARD_USER=admin ADGUARD_PASS=catmap-test bash "$R/bin/$1" 2>&1; }
tag(){ sql "SELECT coalesce(string_agg(category, ',' ORDER BY category), '-') FROM category_ips WHERE ip='$1'"; }

echo "== catmap =="
o=$(run genkan-catmap); rc=$?
[ "$rc" = 0 ] && ok "it runs" || bad "catmap failed (rc $rc): $o"
# Four tagged (.1, .5, .6, .7) and two withheld (.2 shared, .3 contested).
# Until 2026-10-21 this line said "tagged 6, dropped 0" here: the counts
# grepped for a line ending in "!" and csv ended every line "\r\n".
grep -q "tagged 4 ip/category pair(s), dropped 2 shared address(es)" <<<"$o" \
  && ok "and its journal line counts four tagged and two withheld" || bad "its journal line: $o"
[ "$(tag 45.33.20.1)" = video ] && ok "1. an address that only answered for video is tagged video" || bad "45.33.20.1 is '$(tag 45.33.20.1)'"
[ "$(tag 45.33.20.2)" = - ] && ok "2. an address that also answered for an uncategorised name is not, and last run's video tag is withdrawn" \
  || bad "the shared 45.33.20.2 is '$(tag 45.33.20.2)'"
[ "$(tag 45.33.20.3)" = - ] && ok "3. an address that answered for gaming and for video is neither" || bad "the contested 45.33.20.3 is '$(tag 45.33.20.3)'"
[ "$(tag 45.33.20.4)|$(tag 45.33.20.5)" = "-|video" ] && ok "4. googlevideo.com's bare front door taught nothing; its subdomain taught video" \
  || bad "front door / subdomain: $(tag 45.33.20.4) / $(tag 45.33.20.5)"
[ "$(sql "SELECT count(*) FROM category_ips WHERE ip << '0.0.0.0/8' OR ip << '10.0.0.0/8' OR ip << '240.0.0.0/4' OR family(ip) = 6")" = 0 ] \
  && ok "5. a blocked 0.0.0.0, a rewrite to 10.77.0.1, a reserved address and an IPv6 answer are not tagged" \
  || bad "unroutable addresses tagged: $(sql "SELECT string_agg(host(ip),' ') FROM category_ips WHERE ip << '0.0.0.0/8' OR ip << '10.0.0.0/8' OR ip << '240.0.0.0/4' OR family(ip)=6")"
[ "$(tag 45.33.20.6)" = download ] && ok "6. dl.cdn.gametest.example is download, not the gaming domain above it" || bad "45.33.20.6 is '$(tag 45.33.20.6)'"
[ "$(tag 45.33.20.7)" = social ] && [ "$(sort -u "$WORK/served" | tr '\n' ' ')" = "0 1 2 " ] \
  && ok "7. it followed older_than to the second page and stopped at the empty third" || bad "paging: 45.33.20.7 is '$(tag 45.33.20.7)', pages served: $(tr '\n' ' ' < "$WORK/served")"
before=$(sql "SELECT count(*)||'/'||max(seen) FROM category_ips")
kill "$APID" 2>/dev/null; wait "$APID" 2>/dev/null; APID=""
o=$(run genkan-catmap); rc=$?
[ "$rc" = 0 ] && grep -q "AdGuard unavailable" <<<"$o" && [ "$(sql "SELECT count(*)||'/'||max(seen) FROM category_ips")" = "$before" ] \
  && ok "8. AdGuard down: exit 0 so the timer is not failed, it says so, and nothing changed" || bad "AdGuard down: rc $rc, $o"

echo "== servicemap =="
python3 -I "$WORK/adguard.py" "$AP" "$WORK/log.json" "$WORK/served" & APID=$!
for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$AP/" && break; sleep 0.1; done
o=$(run genkan-servicemap); rc=$?
svc(){ sql "SELECT coalesce(string_agg(s.name, ',' ORDER BY s.name), '-') FROM service_ips i JOIN services s ON s.id=i.service_id WHERE i.ip='$1'"; }
[ "$rc" = 0 ] && [ "$(svc 45.33.30.1)|$(svc 45.33.30.2)" = "tubetest|tubetestkids" ] \
  && ok "9. www.tubetest.example is tubetest; app.kids.tubetest.example is the longer suffix, tubetestkids" \
  || bad "servicemap (rc $rc, $o): $(svc 45.33.30.1) / $(svc 45.33.30.2)"

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
