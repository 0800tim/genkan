#!/usr/bin/env bash
# genkan:summary=A real browser through the main flows: a child earns time, a parent presses the buttons.
#
# The other suites ask the servers questions with curl. None of them runs the
# pages' own JavaScript, so a button whose script is broken passes every one of
# them. This suite drives Chromium (Playwright) through what people actually do:
#
#   the child   lands on the portal, opens the Learning home, takes a quiz,
#               gets the answers right, is paid the minutes, sees them on the
#               front page, studies a bank, and offers a job
#   the parent  opens every dashboard page (no script errors, nothing sideways
#               at phone width), gives a child time, approves the job, and
#               changes a setting, checking each button reaches the CLI with
#               the right words
#
# HOUSEHOLD MODE, NOT DEMO. Demo mode turns every control into a no-op, so a
# smoke test there proves the buttons do nothing. Here the portal is the
# household's code path: the browser on 127.0.0.1 IS Rangi's tablet, because
# the throwaway database says that tablet has that address. The dashboard runs
# with a DASH_TOKEN, the way a careful household runs it.
#
# IT NEVER TOUCHES THE HOUSEHOLD:
#   * its own database, seeded with the fictional demo/seed.sql family
#   * KIDNET is a stand-in that writes its arguments to a file and changes
#     nothing; the AdGuard tools beside it do the same
#   * a `docker` that refuses everything is first on the dashboard's PATH, and
#     GW_CONTAINER names a container that does not exist, because the Right
#     now page otherwise adds a counting chain to the gateway's firewall
#   * genkan-health is a stand-in too (GENKAN_ROOT), so the footer never
#     probes the real gateway
#   * both servers bind loopback on high ports
#
#   test/e2e-test.sh            run it (needs Playwright with Chromium)
#   test/e2e-test.sh --serve    start the same servers and wait, to look by hand
#   E2E_HEADED=1 test/e2e-test.sh   watch the browser do it
#
# A browser is heavy: run this on its own, after `free -h`. It first ran on
# the development box on 2026-10-20 with about 8 GB free (research/e2e-first-run-2026-10.md).
#   sudo not required. Needs docker, node, curl, python3 and a running postgres
#   container publishing 5432 on 127.0.0.1.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
PG="${PG_CONTAINER:-postgres}"
DB="genkan_e2e_test_$$"
ROLE="genkan_e2e_test_$$"
PROLE="genkan_e2e_portal_$$"
PW="t$(head -c 9 /dev/urandom | od -An -tx1 | tr -d ' \n')"
TOKEN="dash-$(head -c 6 /dev/urandom | od -An -tx1 | tr -d ' \n')"
# Two free neighbouring ports, below 32768: above it is the kernel's range for
# outgoing connections, and on 2026-10-20 the portal's port was already the
# client end of someone's postgres connection, so the portal could not start.
DP=$(python3 -I -c '
import random, socket
for _ in range(200):
    p, held = random.randrange(20000, 32000), []
    try:
        for q in (p, p + 1):
            s = socket.socket(); held.append(s); s.bind(("127.0.0.1", q))
        print(p); break
    except OSError:
        pass
    finally:
        for s in held: s.close()
') || { echo "could not find two free ports"; exit 1; }
PP=$(( DP + 1 ))
MODE="${1:-run}"
for _t in docker node curl python3; do command -v "$_t" >/dev/null || { echo "MISSING REQUIRED TOOL: $_t"; exit 1; }; done
case "$DB" in kids_network) echo "REFUSING: this suite must never run against the household database"; exit 1;; esac
# The browser half runs as `python3 -E -P`: no PYTHONPATH, no imports from the
# script's own folder, but the user's own packages, because that is where
# `pip install --user playwright` puts it. It ran as `-I`, which also drops the
# user's packages, so on 2026-10-20 the check below found Playwright and the run
# then could not import it. Check and run with the same flags.
PY=(python3 -E -P)
if [ "$MODE" != --serve ]; then
  "${PY[@]}" -c "import playwright.sync_api" 2>/dev/null \
    || { echo "SKIP: needs Playwright for Python (pip install playwright && playwright install chromium)"; exit 2; }
fi
WORK=$(mktemp -d)
PIDS=()
cleanup(){
  for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
  docker exec -i "$PG" psql -U postgres -qc "DROP DATABASE IF EXISTS $DB;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $ROLE;" >/dev/null 2>&1 </dev/null
  docker exec -i "$PG" psql -U postgres -qc "DROP ROLE IF EXISTS $PROLE;" >/dev/null 2>&1 </dev/null
  rm -rf "$WORK"
}
trap cleanup EXIT
sql(){ docker exec -i "$PG" psql -U postgres -d "$DB" -tAc "$1" </dev/null; }

echo "== the demo family, in a database of its own =="
docker exec -i "$PG" psql -U postgres -qc "CREATE DATABASE $DB;" >/dev/null 2>&1 </dev/null || { echo "could not create $DB"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "ALTER DATABASE $DB SET timezone='Pacific/Auckland';" >/dev/null 2>&1 </dev/null
out=$(bash "$R/config/db/load.sh" "$DB" "$PG" 2>&1) || { echo "$out" | tail -5; echo "schema load failed"; exit 1; }
for f in seed seed-learn; do
  docker exec -i "$PG" psql -U postgres -d "$DB" -q -v ON_ERROR_STOP=1 < "$R/demo/$f.sql" >/dev/null 2>&1 || { echo "demo/$f.sql did not load"; exit 1; }
done
# The browser is Rangi's tablet. Nothing else may hold 127.0.0.1.
sql "UPDATE devices SET reserved_ip=NULL WHERE reserved_ip='127.0.0.1';
     UPDATE devices SET reserved_ip='127.0.0.1', claim_pending=false WHERE label='Rangi''s tablet';" >/dev/null
# No bank rests between rounds, so whatever the seed's dice put on today's
# shelf, the bank this suite plays is open. It is set where the portal reads
# it: QUIZ_COOLDOWN_MIN is only the fallback when the database has no
# earn_settings, and the database default (360 minutes) always won.
sql "UPDATE earn_settings SET quiz_cooldown_min=0;
     INSERT INTO earn_settings (child_id, quiz_cooldown_min, set_by)
       SELECT NULL, 0, 'e2e' WHERE NOT EXISTS (SELECT 1 FROM earn_settings WHERE child_id IS NULL);" >/dev/null
[ "$(sql "SELECT count(*) FROM earn_settings_effective WHERE quiz_cooldown_min <> 0")" = 0 ] \
  || { echo "could not switch the quiz rest off in $DB"; exit 1; }
docker exec -i "$PG" psql -U postgres -qc "CREATE ROLE $ROLE LOGIN PASSWORD '$PW' IN ROLE kids_app;
  CREATE ROLE $PROLE LOGIN PASSWORD '$PW' IN ROLE kids_portal;" >/dev/null 2>&1 </dev/null
# The dashboard gets kids_app's rights and nothing more, exactly as at home,
# so a write the dashboard makes without a grant fails here too.

# The stand-ins. Every one appends its arguments to calls.log and says ok.
mkdir -p "$WORK/bin" "$WORK/root/bin" "$WORK/nodocker"
for t in genkan genkan-adguard genkan-adguard-clients; do
  cat > "$WORK/bin/$t" <<EOF
#!/usr/bin/env bash
printf '%s %s\n' "$t" "\$*" >> "$WORK/calls.log"
echo "ok (e2e stand-in, nothing changed)"
EOF
done
cat > "$WORK/nodocker/docker" <<'EOF'
#!/usr/bin/env bash
echo "e2e: docker is switched off for this dashboard" >&2; exit 1
EOF
cat > "$WORK/root/bin/genkan-health" <<'EOF'
#!/usr/bin/env bash
echo '{"version":"e2e","healthy":true,"failures":0,"warnings":0,"checks":[{"status":"ok","key":"e2e","headline":"Stand-in health check","detail":""}]}'
EOF
cp "$R/VERSION" "$WORK/root/VERSION" 2>/dev/null || echo e2e > "$WORK/root/VERSION"
chmod +x "$WORK"/bin/* "$WORK"/root/bin/* "$WORK"/nodocker/docker
: > "$WORK/calls.log"

PATH="$WORK/nodocker:$PATH" \
KIDS_DB_URL="postgres://$ROLE:$PW@127.0.0.1:5432/$DB" GENKAN_DB="$DB" BIND=127.0.0.1 PORT=$DP \
  KIDNET="$WORK/bin/genkan" DASH_TOKEN="$TOKEN" GENKAN_ROOT="$WORK/root" GW_CONTAINER=genkan-e2e-no-such-gateway \
  SPEEDTEST_HOST=127.0.0.1 SPEEDTEST_PORT=9 \
  GENKAN_HEALTH_FILE="$WORK/health.json" GENKAN_WATCH_FILE="$WORK/watch.json" QUIZ_DIR="$R/portal/quizzes" \
  node "$R/dashboard/server.mjs" >"$WORK/dash.log" 2>&1 & PIDS+=($!)
KIDS_PORTAL_DB_URL="postgres://$PROLE:$PW@127.0.0.1:5432/$DB" BIND=127.0.0.1 PORT=$PP QUIZ_DIR="$R/portal/quizzes" \
  node "$R/dashboard/portal.mjs" >"$WORK/portal.log" 2>&1 & PIDS+=($!)
for p in $DP $PP; do for _ in $(seq 1 50); do curl -s -o /dev/null "http://127.0.0.1:$p/" && break; sleep 0.2; done; done
for p in $DP $PP; do curl -s -o /dev/null "http://127.0.0.1:$p/" || { echo "server on :$p did not start"; tail -n 5 "$WORK"/*.log; exit 1; }; done
echo "  dashboard http://127.0.0.1:$DP   portal http://127.0.0.1:$PP (you are Rangi's tablet)"

if [ "$MODE" = --serve ]; then
  echo "  stand-in calls land in $WORK/calls.log. Ctrl-C to stop and drop the database."
  trap 'kill $! 2>/dev/null; exit 0' INT TERM
  while :; do sleep 3600 & wait $!; done
fi

E2E_DASH="http://127.0.0.1:$DP" E2E_PORTAL="http://127.0.0.1:$PP" E2E_CALLS="$WORK/calls.log" \
  E2E_PG="$PG" E2E_DB="$DB" E2E_QUIZ_DIR="$R/portal/quizzes" E2E_SHOTS="${E2E_SHOTS:-}" \
  "${PY[@]}" "$R/test/e2e/smoke.py"
rc=$?
if [ "$rc" != 0 ]; then
  echo "--- dashboard log (last 15) ---"; tail -15 "$WORK/dash.log"
  echo "--- portal log (last 15) ---"; tail -15 "$WORK/portal.log"
fi
exit $rc
