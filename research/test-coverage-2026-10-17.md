# Test coverage, second pass, 2026-10-17

Branch `test-pass-2026-10-17`, on top of `observability-2026-10`, which carries
everything waiting to be merged. The first pass is
`research/test-coverage-2026-10-16.md`; this one covers what was written
after it, on rounds that were not allowed to run tests.

## First runs of suites that had never run

- `test/speedtest-test.sh`: 5 of 5.
- `test/watch-test.sh`: 25 of 25 (the docs said 29; corrected). A watch made
  deliberately over-eager (`WATCH_FAIL_RUNS=1`, alerting on the first run of
  a failure) fails 3 of them, so the suite does catch a watch that breaks the
  alerting rules.

## Before and after

`tools/coverage.sh --root`, every suite, one at a time, on this box. The node
figure now counts `speedtest/*.mjs` as well as `dashboard/*.mjs`; the before
figure was recomputed from the same raw data with the same rule.

| | Before | After |
|---|---|---|
| Suites, all passing | 23 | 25 |
| Checks | 939 | 967 |
| Bash commands | 1,390 / 3,172 (43.8%) | 1,568 / 3,172 (49.4%) |
| Bash functions | 139 / 217 (64.1%) | 147 / 217 (67.7%) |
| Node lines | 8,460 / 11,030 (76.7%) | 8,498 / 11,030 (77.0%) |

| File | Before | After |
|---|---|---|
| `bin/genkan-health` (what the watch reads every five minutes) | 0% | 65.7% |
| `bin/genkan-devicescan` (which address is which device) | 0% | 91.7% |
| `bin/genkan-classify` (run by the scan) | 0% | 48.4% |
| `dashboard/version.mjs` (the footer, and its "the watch has stopped") | 50.0% | 92.2% |

Not measured by line: the watch's logic and the device scan's lease parsing
are Python inside a heredoc, which bash counts as one command and no
coverage tool on this box can see into. They are covered by behaviour.

## What the new tests found

1. **One device's hostname could stop device scanning for the whole house.**
   A hostname is whatever the device calls itself. One with a tab or newline
   in it made the database write fail, so that minute's scan recorded no
   device at all, and every minute after while the lease lasted. Fixed:
   hostnames are kept to legal characters, and a malformed lease is skipped.
2. **An address handed to a new device stopped the scan for everyone.** The
   old row still held the address, the reservation is unique, and the whole
   scan rolled back every minute until the lease expired, so no new device
   was recorded. Fixed: the row with no lease on that address lets go of it.

Both checks fail on the old script (4 of 13) and pass on the new. AdGuard may
already clean hostnames before Genkan sees them; the scan no longer relies on
it.

## New suites

- `test/health-test.sh` (15): the real `genkan-health` against a database of
  its own, made-up container names and a stand-in `systemctl`. The JSON the
  watch reads, a job failing every run and a stopped timer caught (2 of these
  fail against master's health check), every table untouched after four
  runs, the real watch on top raising one urgent alert after two passes, and
  the dashboard footer naming a stopped watch.
- `test/devicescan-test.sh` (13): the real device scan against an AdGuard
  stand-in.

## Still not covered

- `deploy.sh` (0%): it installs onto the real box. The unit path rewrite was
  checked by hand on 2026-10-16.
- `bin/genkan-report`, `bin/genkan-quiz`, `bin/genkan-quiz-suggest`: run by
  hand from the repo.
- `bin/genkan-tor-sync`: tested, but loaded through `eval`, so it reads as 0%.
- 19 of 52 `genkan` verbs, among them the slow lane and `allow-sync`.

## Third pass: every `genkan` verb, and genkan-report (2026-10-17, evening)

Branch `verbs-tests-2026-10-17`, on top of `demo-harden-2026-10-17`, which
carries `perf-ux-2026-10-17` and everything after it. `tools/coverage.sh
--root`, every suite one at a time, each run into a fresh folder. (A first
attempt reused folders from earlier passes, which `coverage.sh` adds to, so
it mixed in traces from older code: it claimed 71% for `bin/genkan`. These
figures are from clean runs.) `test/e2e-test.sh` is left out of both runs: it
drives a browser, and this box allows none.

| | Before | After |
|---|---|---|
| Suites, all passing | 28 | 29 |
| Checks | 1,043 | 1,114 |
| Bash commands | 1,558 / 3,167 (49.2%) | 1,842 / 3,167 (58.2%) |
| Bash functions | 145 / 215 (67.4%) | 169 / 216 (78.2%) |
| Node lines | 9,108 / 11,086 (82.2%) | 9,135 / 11,086 (82.4%) |
| `genkan` verbs run | 33 / 52 | 52 / 52 |

| File | Before | After |
|---|---|---|
| `bin/genkan` | 43.6% (37 / 52 functions) | 66.1% (48 / 53) |
| `bin/genkan-report` | 0% | 98.9% |
| `bin/genkan-adguard-leases` | 0% | 94.1% |

The new suite is `test/verbs-test.sh` (71 checks). It runs as `kids_agent` against
a database of its own, with stand-ins for nft (sets kept in files, a command
line applied all or nothing, as real nft does), getent, AdGuard and the
gateway. 60 of its 70 checks that can run on the old code pass there; the ten
that fail are the bugs below.

### What it found

1. **`allow-sync` could leave the safety net empty.** It flushed the set and
   then added the addresses as two separate calls. When the add failed (the
   gateway restarting between the two, say) the flush had already happened,
   and the help lines were unreachable for a child who was cut off. Proved on
   real nft in a namespace: as two commands the set ends up empty; as one
   command line it is untouched. Fixed with one command line, here and in the
   gateway's own refresh in `gateway/entrypoint.sh`, which had the same fault.
2. **Six lists never said they were empty.** `status`, `unassigned`, `claims`,
   `unclaimed`, `slow-status` and `guest list` ended in `| sed ... || echo
   "(none)"`, and sed succeeds on empty input, so an empty answer printed
   nothing at all. A `listed()` helper says "(clean)", "(none)" and so on.
3. **`ap-check` with the island down exited 1 without a word.** Under
   pipefail, the failed `docker exec` ended the script before it could explain.
4. **`genkan-report` counted chores twice.** Approving a job on the dashboard
   and a job the portal pays on trust both write an approved claim and a
   `task:` time event; the report listed the claim and then counted every
   `task:` event again as "credited by a parent". It now counts only `genkan
   earn` there, and a trusted job no longer reads as "chore approved".
5. **A test could reach the household's AdGuard.** With AdGuard's password
   empty, `genkan-adguard-leases` loads the household's `secrets.env`, which
   also sets the real address. The first draft of this suite emptied the
   password and read the real AdGuard's reservations that way. Nothing was
   written: `--list` reads, `--dry-run` sends nothing, and `--drop` sends
   nothing for a MAC that is not pinned, which neither test MAC was. Fixed
   twice: the tool reads `secrets.env` only for the `kids_network` database,
   and the suite points `GENKAN_ROOT` at its own folder.

Also fixed: `test/demo-test.sh` took the times-tables bank for whichever child
had the fewest quiz minutes, and the demo seed sometimes gives that child a
list without it. It now takes the first bank on the child's own list.

### Still not covered

- `deploy.sh` (0%). (`bin/genkan-quiz-suggest` has test/quiz-suggest-test.sh
  since 2026-10-20, which found that its curiosity signal could list a
  lookup on the watch list, and that it read KIDS_DB but not GENKAN_DB.
  `bin/genkan-quiz` has
  test/quiz-cli-test.sh since 2026-10-20, which found two bugs: its
  whole-directory check read the repo's banks instead of `QUIZ_DIR`, and a
  failed `--force` deleted the bank it was replacing.)
- `bin/genkan` is at 66%: what is left is mostly error branches and the
  verbs' less common sub-commands.
- `test/e2e-test.sh` has never run (it needs a browser: the desktop).
