# Test coverage, measured and raised, 2026-10-16

Branch `test-coverage-2026-10-15`. It is built on `review-2026-10-15` (which
carries all of the 2026-10-03 integration branch) with `public-scan-clean` and
`kid-sees-own-goals` merged in, so the numbers are for everything waiting to be
merged, measured the same way before and after.

## How it was measured

`tools/coverage.sh --root`: every suite in `test/`, one at a time, with bash's
own tracing and node's own coverage switched on. Bash is counted per command
(a multi-line SQL string is one command), node per line of `dashboard/*.mjs`.
It cannot see code run inside a container, and `tor-test.sh` loads
`genkan-tor-sync` through `eval`, so that script reads as unrun although it is
tested. `tools/coverage-report.py` has the full rules.

## Before and after

| | Before | After |
|---|---|---|
| Suites | 18 | 21, all passing |
| Checks | 802 (one meter check failed on a box short of memory, and passed when rerun) | 909 |
| Node lines, `dashboard/` | 7,611 / 10,563 (72.1%) | 8,049 / 10,588 (76.0%) |
| Bash commands, `bin/` and friends | 1,360 / 3,136 (43.4%) | 1,372 / 3,136 (43.8%) |

The files that carry money, identity or the one outbound request:

| File | Before | After |
|---|---|---|
| `dashboard/portal.mjs` (quiz pay, jobs, who a request is, claiming) | 67.6% | 82.0% |
| `dashboard/earn.mjs` (job approval, prices, earning settings) | 59.1% | 73.3% |
| `dashboard/kid-summary.mjs` (the nightly AI note) | 0% | 75.0% |
| `bin/genkan-kid-summary` | 0% | 75.0% |
| `dashboard/kid-insights.mjs` (the brief that would be sent) | 64.2% | 71.5% |
| `dashboard/server.mjs` | 41.9% | 46.3% |
| `bin/genkan` | 43.1% | 43.6% |

`bin/genkan` barely moves, and that is the honest finding about it: the money
verbs were already being run by other suites, but nothing checked what they
did to the ledger. `test/money-cli-test.sh` adds 29 assertions on lines that
were already counted as covered, and found a bug in one of them.

## What the new tests found

1. **The perfect-round bonus paid past the daily quiz cap.** At 7 minutes a
   pass and a 5 minute bonus, a child's day ended on 35 of 30. The Learn to
   earn screen says the bonus counts towards the cap. Fixed.
2. **A claimed device was the child's before any parent confirmed it.** With
   claiming switched on, a device claimed as a sibling without their PIN
   opened the sibling's page and `/me` and claimed a job in their name at
   once. The code's own rule is that a claim grants nothing until a parent
   says yes. Fixed.
3. **A claim PIN could be found by trying them all**, and thirty guesses sent
   at once all got a try. Now ten per address per quarter hour, as signing in
   already was. Fixed. Claiming is off by default, so items 2 and 3 only ever
   mattered to a household that had turned it on.
4. **`genkan budget <kid> <category> none` failed with "permission denied"**
   on a real box: `kids_agent` could not delete from `category_budgets`.
   `meter-test.sh` runs as the superuser and never saw it. Fixed in
   `config/db/grants.sql`; it needs `grants.sql` re-run on the box.

Also queued per child: grading a round and claiming a job. The portal's
1.5 second POST brake already stopped two at once in practice, so this is
hardening, not a bug that was seen.

## Still not covered, riskiest first

- `bin/genkan-health` (0%): no suite runs the real one; `release-test.sh` uses
  a stand-in. It is read-only and was checked by hand on 2026-10-15.
- `dashboard/server.mjs` (46%): most `/api/*` handlers beyond earning are
  reached only by the auth suite, which checks the gate, not the effect.
- `bin/genkan-report` and `bin/genkan-quiz` (0%): run by hand from the repo.
- `deploy.sh` (0%): it installs onto the real box, so it is not something a
  suite should run.
- 19 of 52 `genkan` verbs never run, among them the slow lane, `allow-sync`
  and `iot`.
