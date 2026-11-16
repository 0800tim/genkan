# The browser suite's first run, 2026-10-20

`test/e2e-test.sh` had never driven a browser: earlier rounds believed the development box
had none. It has Playwright with Chromium (`~/.local/bin/playwright`). This is
the first run, then `tools/screenshots.py` at 390 and 1280, then the portal's
tap targets measured against research/portal-a11y-2026-10.md.

Branch `e2e-run-2026-10-20`, off the stack's tip (`docs-reconcile-2026-10-20`)
rather than the briefed `bank-import-2026-10-18`, so the fixes sit on what will
merge. Separate worktree. `free -h` first (about 8 GB available, swap already
heavy), one Chromium at a time and closed each time, the suite's own throwaway
database and loopback ports only. The household database, the gateway and the
demo containers were not touched, and no `genkan_` database was left behind.

**Result: 68 of 68**, on the seventh run. The first six found what follows.

## What the first runs found, and the fix for each

| # | Found | Kind | Fix | Check that fails on the old code |
|---|---|---|---|---|
| 1 | The suite could never run where Playwright is a `pip install --user`: it checked for Playwright with plain `python3`, then ran the script with `python3 -I`, which drops the user's packages, so the check passed and the run could not import it | suite | check and run with the same `python3 -E -P` (no PYTHONPATH, no imports from the script's folder, the user's packages allowed) | the run itself (run 2 crashed on the import) |
| 2 | Ports were drawn from 31000 to 39999, inside the kernel's range for outgoing connections (32768 up). Run 1's portal port was already the client end of another process's postgres connection, so the portal could not start | suite | two free neighbouring ports below 32768, checked by binding | run 1 |
| 3 | `tail -5 file1 file2` is refused by this box's `tail` (uutils), so the "did not start" message hid the servers' logs | suite | `tail -n 5` | run 1 |
| 4 | **The dashboard crashed when the gateway would not read its input.** The live wire pipes its counting rules into `docker exec -i genkan-gw nft -f -`; when docker exits first (the gateway is down, or here the suite's stand-in docker), the write fails with EPIPE, nothing caught it, and the whole dashboard process died. A race, so most loads survived; run 6 lost it on Home and every page after | **product** (`dashboard/live.mjs`, since 2026-08-29; master has it) | ignore the stdin error; the exec callback already reports the failure | `test/dashboard-auth-test.sh` section 4 feeds a megabyte to a command that exits without reading: the old code dies with `write EPIPE` every time, the new one returns a failed read |
| 5 | **The parent's Home scrolled sideways on a phone** (864 px on a 390 px screen) whenever the gateway could not be read: the "On the wire now" strip shows the reason, which is docker's own words, up to 140 characters with an unbroken container name, in a box that never shrinks | **product** (`dashboard/liveui.mjs`) | the figure is capped at 42% of the strip; the reason wraps, stops at two lines, and keeps the full text in a tooltip | the suite's existing "no dashboard page scrolls sideways at 390 px" (failed runs 3 and 4) |
| 6 | **"Read up" hung past the edge of its card** on the portal's front page and hub at 390 px, by 4 to 14 px: a quiz card with a long title ("Astronomy and the Night Sky") would not shrink below its own width. The page-wide sideways check could not see it, because it stayed inside the screen | **product** (`dashboard/portal.mjs`) | the card may shrink (`min-width:0`). That alone squeezed titles until words broke mid-word ("Kingdo m"), so on a phone the minutes now sit under the title; and the row, not the card, carries the gap, so Read up ends where its card ends | new: "nothing on <page> sticks out of its card at 390 px" for the front page (fold open), `/badges`, `/me`, `/hub`, `/learn` and a study page; on the old CSS it lists every offending Read up |
| 7 | **The demo seed dated today's quiz passes in the future.** Passes were placed at 16:20 plus up to three hours, today included, so before evening a pass could sit hours ahead of now. A pass rests its bank for six hours from when it happened, so on those days Rangi's times tables was greyed out and the suite could not click it. The public demo shows the same: passes "later today" | **product** (`demo/seed.sql`) | today's rows are kept only if already played | new in `test/demo-test.sh`: "nothing in the demo is dated in the future" (5 such rows on the old seed at 14:20) |
| 8 | The suite set `QUIZ_COOLDOWN_MIN=0` for the portal, but that is only the fallback when the database has no earn settings. The database's 360 minutes always won, so even with #7 fixed an evening run would find the bank resting after a real pass that afternoon | suite | the cooldown is set to 0 in the throwaway database, where the portal reads it, and checked | run 4 |
| 9 | The year picker check read the address before the picker's page had loaded (`wait_for_load_state` returns at once when the old page is already loaded). The picker itself works | suite | wait for the `?year=` address | run 3 |
| 10 | The front page now folds the banks furthest from the child's year into "N more subjects to try", and the suite clicked a folded, invisible link | suite | open the fold when the bank is inside it | run 3 |
| 11 | Step screenshots were named after the step, so "dashboard /kid/rangi at 390" became a folder | suite | file names made safe | (cosmetic) |
| 12 | `tools/screenshots.py` caught the wordmark mid-cascade, a garbled "GI" | tool | contexts use reduced motion, which the page already honours | (looked at) |

`test/demo-test.sh` also passes `QUIZ_COOLDOWN_MIN=0`, to the same no effect.
It does not depend on it (it plays the first bank on the child's list), so it
is left alone.

## The screenshots

`tools/screenshots.py`, after the fixes: 68 pictures, every dashboard page and
five portal pages, at 390 (two pixels to the point) and 1280, light and dark.
None scrolls sideways. Looked at as contact sheets and, where something looked
wrong, at full size. Apart from #5, #6 and #12 above, the layouts hold at both
widths in both schemes.

One thing for Tim rather than a fix: `/badges` shows "Tried something new" four
times for a child who has tried four banks, with nothing to tell them apart.
Naming the bank on each would be clearer; it is a wording and design call.

## The tap targets, measured

research/portal-a11y-2026-10.md estimated each control's height from its CSS
and asked a browser to confirm. Measured in Chromium at 390 px on the
suite's family:

| Control | Estimated | Measured |
|---|---|---|
| A quiz answer | 44 | 46 |
| "I did this" on a job | 45 | 44 |
| "Learning by year", "My time", "My badges" | 45 | 45 |
| Every link on `/learn` (Read up, Quiz, crumbs) | 44 | 44 to 47 |
| The year picker / its Go | 45 / 45 | 47 / 44 |
| The folds ("39 more subjects", "Other years") | 45 | 45 |
| `/me`'s links | 45 | 45 |
| "Read up" on the front page | | 59 to 113 (the height of its card) |

Every one is at least 44. Two sit exactly on it. The only control under 44 on
these pages is "Learning" inside the sentence under the quizzes (15 px), which
WCAG and the note both exempt. Not measured: the demo switcher, which exists
only under GENKAN_DEMO.

## Not done here

- The focus ring when tabbing through: a person at a keyboard.
- The deployed dashboard and portal were not looked at, by design. The live
  dashboard has bug #4 until this branch is merged and kids-dashboard is
  restarted. Its journal, which goes back only to its start on 10 October,
  shows no crash since.
- The public demos keep the old seed (#7) until this branch is merged and
  their nightly `demo/reseed.sh` reads the new `demo/seed.sql`; they were not
  reseeded or restarted.

## Also run, one at a time, all passing

`test/dashboard-auth-test.sh` 20, `test/portal-test.sh` 64,
`test/a11y-test.sh` 9, `test/demo-test.sh` 37, `tools/check-pages.sh` against
a throwaway dashboard (every inline script parses).
