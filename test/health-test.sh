#!/usr/bin/env bash
# genkan:summary=Runs the real genkan-health against a broken stand-in household, and the watch on top of it.
#
# genkan-health is what a worried parent runs, what an upgrade asks before it
# keeps a new version, and (since 2026-10-16) what bin/genkan-watch reads every
# five minutes to decide whether to wake anybody. test/release-test.sh uses a
# stand-in for it, so until this suite nothing ran the real one. Here it runs
# against a database of its own, container names that do not exist, and a
# systemctl the suite controls:
#
#   1. --json is one valid document, says unhealthy, exits non-zero, and every
#      check has the four fields the watch and the dashboard read
#   2. a missing gateway is a FAIL; a readable database is OK
#   3. a job whose timer is on but whose every run fails is a FAIL, and so is
#      a timer that has stopped (it used to read both as "running")
#   4. it changes nothing: every table's row count is the same afterwards
#   5. the real watch on top of the real health raises one urgent alert that
#      names the problem, after two passes
#   6. the dashboard footer says when the watch itself has stopped
#   7. silence in the records is worded honestly ("no record", never "since
#      never"), and devices with a private wifi address, which Genkan files
#      as guests and does not record, are counted and explained
#   8. the dashboard's HTTPS certificate: valid is OK, under 14 days or
#      expired or unreadable is a warning, and no certificate says nothing
#
# IT NEVER TOUCHES THE HOUSEHOLD: its own database, made-up container names,
# and its own result file (it would otherwise refresh the dashboard's).
#
#   sudo not required. Needs docker, python3 and a running postgres container.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_health_test_$$"
for _t in docker python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
pass=0; fail=0
ok(){  pass=$((pass+1)); printf '  \033[32mPASS\033[0m  %s\n' "$1"; }
bad(){ fail=$((fail+1)); printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }
WORK=$(mktemp -d)
cleanup(){ docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null; rm -rf "$WORK"; }
trap cleanup EXIT
psql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" 2>&1 </dev/null; }

echo "== a database of its own, a household with no gateway =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
ROLE=postgres
docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/config/db/grants.sql" >/dev/null 2>&1 && ROLE=kids_agent
ok "schema loaded; health runs as $ROLE"

# The stand-in systemctl, on the PATH ahead of the real one. Each timer listed
# in $WORK/units/<name>.enabled is enabled; <name>.stopped makes the timer
# inactive; <name>.failed makes the last run of its service a failure.
mkdir -p "$WORK/bin" "$WORK/units"
cat > "$WORK/bin/systemctl" <<EOF
#!/usr/bin/env bash
U="$WORK/units"
case "\$1" in
  list-unit-files) n=\${2%.timer}; [ -f "\$U/\$n.enabled" ];;
  is-enabled) n=\${2%.timer}; [ -f "\$U/\$n.enabled" ] && { echo enabled; exit 0; }; echo disabled; exit 1;;
  is-active)  n=\${2%.timer}; [ -f "\$U/\$n.stopped" ] && { echo inactive; exit 3; }; echo active;;
  # --quiet prints nothing, exactly as the real one does: genkan-health relies
  # on that and does not redirect this call.
  is-failed)  q=0; [ "\$2" = --quiet ] && { q=1; shift; }; n=\${2%.service}
              if [ -f "\$U/\$n.failed" ]; then [ \$q = 1 ] || echo failed; exit 0; fi
              [ \$q = 1 ] || echo active; exit 1;;
  show) case "\$2" in *.timer) echo "@\$(date +%s)";; *) echo success;; esac;;
  *) exit 0;;
esac
EOF
chmod +x "$WORK/bin/systemctl"
for t in kids-meter kids-dnslog kids-schedule kids-notify; do touch "$WORK/units/$t.enabled"; done
ENVS=(PATH="$WORK/bin:$PATH" PG_CONTAINER="$PG" GENKAN_DB="$DB" GENKAN_DB_ROLE="$ROLE"
      GW_CONTAINER=genkan-test-no-gw ADGUARD_CONTAINER=genkan-test-no-ag PORTAL_CONTAINER=genkan-test-no-portal
      SPEED_CONTAINER=genkan-test-no-speed GENKAN_HEALTH_FILE="$WORK/health-cache.json"
      TOR_NODES_FILE="$WORK/tor-nodes.txt" GENKAN_TLS_CERT="$WORK/no-such.crt")
H(){ env "${ENVS[@]}" bash "$R/bin/genkan-health" "$@"; }
counts(){ psql "SELECT string_agg(relname||'='||n, ',' ORDER BY relname) FROM (
                 SELECT c.relname, (xpath('/row/n/text()', query_to_xml('SELECT count(*) AS n FROM public.'||quote_ident(c.relname), false, true, '')))[1]::text AS n
                   FROM pg_class c JOIN pg_namespace s ON s.oid=c.relnamespace
                  WHERE s.nspname='public' AND c.relkind='r') t"; }
before=$(counts)

echo "== 1. the JSON the watch and the dashboard read =="
H --json > "$WORK/h.json"; rc=$?
[ "$rc" != 0 ] && ok "an unhealthy household exits non-zero ($rc)" || bad "exit code was 0 with no gateway"
python3 - "$WORK/h.json" <<'PY' && ok "one valid document: healthy false, and every check has status, key, headline and detail" || bad "the JSON: $(head -c 300 "$WORK/h.json")"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["healthy"] is False and d["failures"] >= 1, d
assert d["checks"] and all({"status", "key", "headline", "detail"} <= set(c) for c in d["checks"])
assert all(c["status"] in ("ok", "warn", "fail") for c in d["checks"])
PY
[ -s "$WORK/health-cache.json" ] && ok "it leaves its answer in the result file it was given" || bad "no result file written"

st(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" ".join(c["status"] for c in d["checks"] if c["key"]==sys.argv[2]))' "$WORK/h.json" "$1"; }
echo "== 2. what it finds =="
[ "$(st gateway)" = fail ] && ok "no gateway is a FAIL" || bad "gateway check: '$(st gateway)'"
[ "$(st database)" = ok ] && ok "a readable database is OK" || bad "database check: '$(st database)'"

echo "== 3. jobs that fail, and timers that stop =="
[ "$(st timers)" = ok ] && ok "four healthy jobs read as running" || bad "timers with nothing wrong: '$(st timers)'"
touch "$WORK/units/kids-meter.failed"
H --json > "$WORK/h.json"
[ "$(st timers)" = fail ] && grep -q 'failing every time they run' "$WORK/h.json" && grep -q 'kids-meter' "$WORK/h.json" \
  && ok "a meter whose timer is on but whose every run fails is a FAIL, named" || bad "a failing meter: '$(st timers)'"
rm -f "$WORK/units/kids-meter.failed"; touch "$WORK/units/kids-notify.stopped"
H --json > "$WORK/h.json"
[ "$(st timers)" = fail ] && grep -q 'have stopped' "$WORK/h.json" && grep -q 'kids-notify' "$WORK/h.json" \
  && ok "a stopped notify timer is a FAIL, named" || bad "a stopped timer: '$(st timers)'"
rm -f "$WORK/units/kids-notify.stopped"

echo "== 4. it changes nothing =="
H >/dev/null; H --json >/dev/null
[ "$(counts)" = "$before" ] && ok "every table has the same number of rows after four runs" || bad "health changed the database"

echo "== 5. the watch, on top of the real health =="
W(){ env "${ENVS[@]}" GENKAN_HEALTH_CMD="$R/bin/genkan-health" WATCH_SYSTEMCTL="$WORK/bin/systemctl" \
       GENKAN_WATCH_FILE="$WORK/watch.json" GENKAN_BACKUP_GLOBS="$WORK/none-*.gz" bash "$R/bin/genkan-watch" "$@" 2>&1; }
W >/dev/null
[ "$(psql "SELECT count(*) FROM alerts WHERE category='watch'")" = 0 ] && ok "one pass with no gateway raises nothing yet" || bad "alerted on the first pass"
W >/dev/null
n=$(psql "SELECT count(*) FROM alerts WHERE category='watch' AND detail LIKE 'The gateway is NOT running%'")
[ "$n" = 1 ] && ok "the second pass raises one urgent alert: the gateway is not running" \
  || bad "after two passes: $(psql "SELECT detail FROM alerts WHERE category='watch'")"

echo "== 6. the dashboard says when the watch itself has stopped =="
# The watch cannot alert about itself stopping, so the footer reads its
# heartbeat file. An hour old: say so. Fresh: say nothing. Missing (a box that
# never ran the watch): say nothing.
foot(){ ( cd "$R/dashboard" && GENKAN_HEALTH_FILE="$WORK/health-cache.json" GENKAN_WATCH_FILE="$1" \
          node --input-type=module -e 'import { versionFooter } from "./version.mjs"; console.log(versionFooter()); process.exit(0)' 2>&1 ); }
H --json >/dev/null   # a fresh result file, so the footer reads it and runs nothing
touch -d '1 hour ago' "$WORK/old-watch.json"; touch "$WORK/new-watch.json"
foot "$WORK/old-watch.json" | grep -q "watch last ran 1 hour ago" && ok "an hour-old heartbeat: the footer says the watch has stopped" \
  || bad "old heartbeat footer: $(foot "$WORK/old-watch.json" | grep -o '<span>[^<]*</span>' | tail -1)"
foot "$WORK/new-watch.json" | grep -q "watch last ran" && bad "a fresh heartbeat still warned" || ok "a fresh heartbeat: nothing said"
foot "$WORK/no-such-watch.json" | grep -q "watch last ran" && bad "a box with no watch was warned about it" || ok "no heartbeat file at all: nothing said"

echo "== 7. silence in the records, and devices it cannot record =="
# The suite's database has no dns_log rows, so the island check always fires
# here. It used to say "since never". A stand-in docker answers the made-up
# gateway's neighbour table from a file and hands everything else to the real
# docker, so the database calls still work.
REAL_DOCKER="$(command -v docker)"
mkdir -p "$WORK/nbin"; : > "$WORK/neigh"
cat > "$WORK/nbin/docker" <<EOF
#!/usr/bin/env bash
if [ "\$1 \$2 \$3 \$4" = "exec genkan-test-no-gw ip neigh" ]; then cat "$WORK/neigh"; exit 0; fi
exec "$REAL_DOCKER" "\$@"
EOF
chmod +x "$WORK/nbin/docker"
HN(){ env "${ENVS[@]}" PATH="$WORK/nbin:$WORK/bin:$PATH" bash "$R/bin/genkan-health" --json > "$WORK/h.json"; }
isl(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" || ".join(c[sys.argv[2]] for c in d["checks"] if c["key"]=="island"))' "$WORK/h.json" "$1"; }
HN
case "$(isl headline)" in *"since never"*) bad "the headline still says since never: $(isl headline)";;
  *"no record"*) ok "an empty record says Genkan has no record, not since never";; *) bad "island headline: '$(isl headline)'";; esac
isl detail | grep -q 'private' && bad "no devices on the wire, yet it talked about private addresses" || ok "with nobody on the wire it says nothing about private addresses"
printf '%s\n' '192.168.60.100 lladdr cc:dd:ee:00:00:01 REACHABLE' '192.168.60.148 lladdr de:ad:be:ef:00:02 REACHABLE' > "$WORK/neigh"
HN
isl detail | grep -q '^1 device on the kids.* wifi right now uses a private' \
  && ok "a phone with a private wifi address is counted (1), and the access point's real address is not" || bad "one private device: '$(isl detail | head -c 200)'"
isl detail | grep -q 'Private Wi-Fi Address' && ok "and it says how to turn the private address off" || bad "no instructions in: '$(isl detail | head -c 200)'"
printf '%s\n' '192.168.60.100 lladdr cc:dd:ee:00:00:01 REACHABLE' '192.168.60.148 lladdr de:ad:be:ef:00:02 STALE' \
  '192.168.60.150 lladdr DE:AD:BE:EF:00:03 DELAY' '192.168.60.151 lladdr 02:11:22:33:44:56 FAILED' '192.168.60.152 INCOMPLETE' > "$WORK/neigh"
HN
isl detail | grep -q '^2 devices on the kids.* wifi right now use a private' \
  && ok "two private devices are counted; a FAILED or INCOMPLETE entry is not" || bad "two private devices: '$(isl detail | head -c 200)'"

echo "== 8. the dashboard's HTTPS certificate =="
# Throwaway self-signed certificates with chosen end dates. The household's
# own certificate is never read: ENVS points GENKAN_TLS_CERT into $WORK.
mkcert(){ openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$WORK/k.pem" \
            -out "$WORK/$1.crt" -subj "/CN=genkan-test" -not_before "$2" -not_after "$3" >/dev/null 2>&1; }
utc(){ date -u -d "$1" +%Y%m%d%H%M%SZ; }
mkcert long "$(utc '-1 day')" "$(utc '+60 days')"; mkcert soon "$(utc '-80 days')" "$(utc '+5 days 2 hours')"
mkcert gone "$(utc '-100 days')" "$(utc '-2 days')"; echo "not a certificate" > "$WORK/junk.crt"
HT(){ env "${ENVS[@]}" GENKAN_TLS_CERT="$WORK/$1.crt" bash "$R/bin/genkan-health" --json > "$WORK/h.json"; }
tls(){ python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(" || ".join(c["status"]+": "+c["headline"]+" / "+c["detail"] for c in d["checks"] if c["key"]=="tls"))' "$WORK/h.json"; }
HT no-such; [ -z "$(tls)" ] && ok "no certificate at all (HTTPS never set up): nothing said" || bad "no certificate: '$(tls)'"
HT long; case "$(tls)" in "ok: "*"is valid"*) ok "60 days left is OK";; *) bad "60 days left: '$(tls)'";; esac
HT soon; case "$(tls)" in "warn: "*"runs out in 5 days"*"enable-https.sh"*) ok "5 days left is a warning that says how to renew";; *) bad "5 days left: '$(tls)'";; esac
HT gone; case "$(tls)" in "warn: "*"has expired"*) ok "an expired certificate is a warning, not a failure";; *) bad "expired: '$(tls)'";; esac
HT junk; case "$(tls)" in "warn: "*"cannot be read"*) ok "a file that is not a certificate is a warning";; *) bad "junk file: '$(tls)'";; esac

echo
echo "passed $pass, failed $fail"
[ "$fail" = 0 ]
