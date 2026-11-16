#!/usr/bin/env bash
# genkan:summary=Run test suites while recording which lines of bin/ and dashboard/ they actually ran.
#
#   tools/coverage.sh [--out DIR] [--root] [suite ...]
#
#   suite      a name in test/ without .sh (portal-test, meter-test, ...).
#              Default: every suite that does not need root.
#   --root     also run the suites that need root, through sudo.
#   --out DIR  where the raw traces and the report go (default: a new temp dir).
#              An existing DIR is added to, so a run that was stopped part way
#              can be finished with just the suites it did not reach.
#
# There is no coverage tool on the box and the project should not need one, so
# this uses what bash and node already do:
#
#   bash   BASH_ENV points every non-interactive bash at a two-line file that
#          turns on xtrace into a file of its own, with the script and line in
#          PS4. Every script a suite starts is traced, however deeply nested.
#   node   NODE_V8_COVERAGE, plus tools/coverage-node-hook.mjs so a server
#          stopped with kill still writes what it ran.
#
# What it cannot see: anything run inside a container (the gateway's
# entrypoint, the portal container), and installed copies under
# /usr/local/bin, which are a different version anyway. tools/coverage-report.py
# says how it counts.
#
# Suites still run ONE AT A TIME, as CLAUDE.md requires. Each one's pass/fail
# goes in the report beside the numbers: coverage from a failing suite is not
# evidence of anything.
set -u
R="$(cd "$(dirname "$0")/.." && pwd)"
OUT=""; ROOT=0; SUITES=()
while [ $# -gt 0 ]; do
  case "$1" in
    --out) OUT="${2:?--out needs a directory}"; shift 2;;
    --root) ROOT=1; shift;;
    -h|--help) sed -n '3,14p' "$0" | sed 's/^# \{0,1\}//'; exit 0;;
    -*) echo "coverage.sh: unknown option $1 (try --help)" >&2; exit 2;;
    *) SUITES+=("$1"); shift;;
  esac
done
[ -n "$OUT" ] || OUT="$(mktemp -d)"
mkdir -p "$OUT/bash" "$OUT/node" "$OUT/logs"
OUT="$(cd "$OUT" && pwd)"

needs_root(){ grep -qE 'id -u|run with sudo' "$R/test/$1.sh"; }
if [ "${#SUITES[@]}" = 0 ]; then
  for f in "$R"/test/*-test.sh; do
    s="$(basename "$f" .sh)"
    if needs_root "$s" && [ "$ROOT" = 0 ]; then continue; fi
    SUITES+=("$s")
  done
fi

cat > "$OUT/bash-env.sh" <<EOF
# tools/coverage.sh: trace this shell into a file of its own.
if exec {__gkcov}>>"$OUT/bash/\$\$.\$RANDOM.trace"; then
  BASH_XTRACEFD=\$__gkcov
  # The default matters: a script fed on stdin under set -u has no
  # BASH_SOURCE[0], and a bare one there fails the traced command itself.
  PS4='+\${BASH_SOURCE[0]-}|\${LINENO}|'
  set -x
fi 2>/dev/null
EOF

ENVV=(BASH_ENV="$OUT/bash-env.sh" NODE_V8_COVERAGE="$OUT/node"
      NODE_OPTIONS="--import=file://$R/tools/coverage-node-hook.mjs")
touch "$OUT/suites.txt"
for s in "${SUITES[@]}"; do
  [ -f "$R/test/$s.sh" ] || { echo "coverage.sh: no suite test/$s.sh" >&2; continue; }
  printf '%-22s ' "$s"
  start=$(date +%s)
  if needs_root "$s"; then sudo env "${ENVV[@]}" "$R/test/$s.sh" >"$OUT/logs/$s.log" 2>&1
  else env "${ENVV[@]}" "$R/test/$s.sh" >"$OUT/logs/$s.log" 2>&1; fi
  rc=$?
  tally=$(grep -aoE 'passed [0-9]+, failed [0-9]+|[0-9]+ passed, [0-9]+ failed|PASS(ED)?:? *[0-9]+' "$OUT/logs/$s.log" | tail -1)
  printf '%s\t%s\t%s\t%ss\n' "$s" "$rc" "${tally:-?}" "$(( $(date +%s) - start ))" | tee -a "$OUT/suites.txt" | cut -f2-
done
[ "$(id -u)" = 0 ] || sudo -n chown -R "$(id -u):$(id -g)" "$OUT" 2>/dev/null || true
python3 -I "$R/tools/coverage-report.py" "$R" "$OUT" | tee "$OUT/report.txt"
echo "raw traces and logs: $OUT"
