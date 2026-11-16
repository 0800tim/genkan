# Merge readiness, 2026-10-20

One paper for the whole stack: what merges, what Tim decides first, what to
check, and the steps after, in order. Written on branch
`merge-readiness-2026-10-20` in a separate worktree, because the main folder
is live (kids-dashboard and the host portal run from it). Nothing here was
merged, deployed or restarted.

**What to merge: `camera-hub-app-2026-11-17`**, 149 commits ahead of master
(updated 2026-11-16; Part 3 has every suite run on `file-bank-fields`, and the
suites each later commit touches were run again on its own tip: on
2026-11-16, health-test 25/25, release-test 42/42, firewall-test 71/71,
container-test 37/37, iot-policy-test 50/50, schema-test 122/122,
db-role-test 149/149; on 2026-11-17 cameras-test 39/39, demo-test 37/37, notify-api-test 16/16, barkwatch-test 15/15, db-role-test 160/160, firewall-test 75/75, cameras-test 65/65, a11y-test 9/9). **It fixes a bedtime bug the live box has today**: a child who runs
out of time before bedtime is back online from midnight until morning
(DECISIONS.md, "Only a parent's on is a release"). When this paper was
first written the tip was `quiz-suggest-tests-2026-10-20`, 91 ahead. The brief for this paper
named `bank-import-2026-10-18` (83 ahead), but eight commits landed on top of
it on 2026-10-20, and one of them changes how deploy must be run (step 5
below), so the paper covers the tip. Master is an ancestor of the tip, so the
merge is a fast-forward: no conflicts to resolve. **Since then** the tip has
moved twenty-five times, each a branch on top of the last: `backup-plan-2026-10-20`,
`docs-reconcile-2026-10-20`, `e2e-run-2026-10-20`,
`bank-years-tests-2026-10-20`, `segwatch-decisions-2026-10-20`,
`digest-route-design-2026-10-20`, `kid-goal-proposals-2026-10-20`,
`price-learning-2026-10-20`, `grant-wording-2026-10-20`,
`bank-year-note-2026-10-21`, `notify-host-2026-10-21`,
`publish-test-2026-10-21`, `catmap-test-2026-10-21`, `pack-cli-2026-10-21`,
`schedule-cli-2026-10-21`, `file-bank-fields-2026-10-21`,
`setby-review-2026-10-21` (the bedtime fix), `https-port-8444-2026-11-16`
(the dashboard's HTTPS moved to :8444, already done by hand on the live box
the same evening, so step 5 needs nothing extra for it),
`health-guest-wording-2026-11-16`, `health-cert-expiry-2026-11-16` and now
`camera-hub-2026-11-16` (a camera hub on the host may reach named cameras,
with a camera watch; DECISIONS.md "A camera hub on the host") and now
`camera-hub-ui-2026-11-17` (the hub's Cameras page and stream server,
docs/CAMERAS.md) and now `camera-bark-2026-11-17` (bark alerts, and the
alerts grant a fresh install was missing), `camera-hub-review-2026-11-17` (the
fixes from a security review of the hub) and now `camera-hub-app-2026-11-17`
(the Cameras page like the camera's own app, and the dashboard's menu), the
one to merge.

The stack is local. This clone has no remote; publishing to the public repo is
`tools/publish.sh`, which exports the tree, scans it for private values and
refuses if anything leaks. That is Tim's step, after the merge, if he wants
the public repo to have it.

## What is in it, oldest first

| Branch | What it adds |
|---|---|
| everything from 2026-10-03 to 10-16 | segment watch, dinner ends itself, grants for today, video and social metering, Tor alerts, the portal security fixes, the child's goals page, the public scan clean-up (the branches the old page listed) |
| `review-2026-10-15`, `test-coverage-2026-10-15` | two weeks of code review, the first coverage pass |
| `security-review-2026-10`, `docs-handover-2026-10` | the October security review, README and runbooks |
| `observability-2026-10` | `genkan-watch`: one alert per real problem, a morning digest |
| `test-pass-2026-10-17`, `perf-ux-2026-10-17` | the second test pass; performance and accessibility of the pages |
| `portal-role-2026-10-17` | the `kids_portal` database role (not switched on: step 10) |
| `deploy-read-2026-10-17` | load.sh safe to re-run (it used to add three made-up children); deploy restarts the portal and speed test |
| `security-watch-2026-10-17` | the segment watch hears a DHCP server using the gateway's address |
| `e2e-smoke-2026-10-17` | the browser suite (never run: the desktop) |
| `deps-2026-10-17` | pg 8.23.1, containers on Node 24, the voice images fixed |
| `demo-harden-2026-10-17` | the public demo off the superuser, a POST budget per visitor |
| `verbs-tests-2026-10-17` | tests for every `genkan` verb; the safety net could be left empty, fixed |
| `digest-delivery-2026-10-18` | the weekly digest message (timer installed, off) |
| `pin-decisions-2026-10-18` | two PROPOSED PIN decisions (docs only) |
| `portal-a11y-2026-10-18` | the kids' portal's contrast and tap targets |
| `bank-import-2026-10-18` | import a whole JSON quiz bank on the dashboard |
| `adguard-seed-2026-10-20` | AdGuard's password hash written outside git |
| `demo-portal-budget-2026-10-20` | the demo portal's POST budget |
| `bank-years-2026-10-20`, `bank-years-editor-2026-10-20` | a database bank keeps its subject and school years |
| `pin-may-earn-2026-10-20` | `portal_settings.pin_may_earn` works (off by default) |
| `learn-note-fold-2026-10-20` | the parents' note on the Learning home behind "For grown-ups" |
| `quiz-cli-tests-2026-10-20`, `quiz-suggest-tests-2026-10-20` | tests for `genkan-quiz` and `genkan-quiz-suggest`, and the bugs they found |

## The live box today (checked 2026-10-20, 12:44)

`genkan-health` on the installed (master) code: everything OK except **the
kids' network card has no cable signal**, and nothing on the island has looked
anything up since Wednesday 30 September, 10:34. On 2026-10-16 the card was
missing altogether; it is present now, unplugged. The firewall is complete and
the safety net is in place. No notification route is set, so no alert reaches
a phone. Nine `kids-*` timers are enabled. `kids-dashboard` and the host copy of the
portal (`kids-portal.service`) are both running from the main folder.

## Part 1: decide before merging

These change what the household's children experience the moment the merge is
deployed, or put content in front of them, so they are Tim's to say yes to.

1. **The te reo and Pacific drafts.** `portal/quizzes/te-reo-next-steps.json`
   (59 questions) and `portal/quizzes/pacific-neighbours.json` (48) are new in
   the stack (commit `20c7e10`, 2026-10-03). They are drafts that need a fluent
   speaker's read before a child learns from them. Either get that read, or
   remove the two files on the branch before merging (one commit). The live
   `te-reo-basics` bank is on master already and is not part of this.
2. **"A social limit nothing could reach"** (DECISIONS.md, PROPOSED,
   2026-10-03). Built and inside the stack: merging puts it into force. A
   social limit a parent has set on the Family page starts actually limiting,
   which it has never done. One thing to weigh (found 2026-10-21): social
   minutes come from `genkan-servicemap`'s addresses, and servicemap has none
   of catmap's guards. An address shared with other services, or a CDN's
   front door, is tagged with whichever service asked for it, so ordinary
   traffic to a shared edge can count as a social minute. catmap learned the
   same lesson as "the whole house watching video". Adding the guard to
   servicemap would under-count rather than over-count; it is a small change
   and has not been made, because it changes what this decision enforces.
3. **"Dinner is a clock, not a block on anybody"** (PROPOSED, 2026-10-03).
   Built and inside the stack: merging changes what the dinner button does
   (it ends by itself, and no longer relabels a bedtime as a parent's block).
4. **Video counts both directions** (commit `3d38555`, METERING.md). The video
   meter counted only what a device sends, so a child's YouTube limit charged
   about 2 minutes where an hour had been watched. Merging makes video limits
   real. A child used to an unlimited evening will notice.
5. **"How many PIN guesses, and counted against what"** and **"A PIN digest a
   child cannot simply run through"** (PROPOSED, 2026-10-18). Docs only:
   nothing is built, so merging does not put either into force. They can be
   decided after the merge; they are listed here because they are the other
   two PROPOSED entries in DECISIONS.md.

## Part 2: decide after merging, any time

6. **The weekly digest timer.** Installed by deploy, left off. On:
   `sudo systemctl enable --now kids-weekly-digest.timer`. It is only worth it
   once a notification route exists (step 12).
7. **The "come find me" wording.** The page a child sees when a site is
   blocked for safety tells them about the help lines in one 37-word sentence
   that reads at NZ Year 15.8. research/portal-a11y-2026-10.md proposes the
   same words, shorter (Year 6.1, 3.5 and 3.4). docs/tor-and-safety.md sets
   this page's voice, so it waits for Tim.
8. **A 14px floor for the portal's small print.** Some secondary text is 12 to
   13px. It passes contrast now; whether to raise it is a layout call best
   made with screenshots (the desktop).
9. **The segment alert's priority.** A child with a laptop can raise the
   priority-5 `segment` alert (it rings through do-not-disturb) once an hour on
   purpose. Keep it, drop it to 4, or hold it in quiet hours
   (docs/SECURITY-REVIEW-2026-10.md, round two, item 3).
10. **The three stray `children` rows** (named on the hivemind page) and
    whether `kids-portal.service`, the host copy of the portal on the tailnet
    with the whole secrets.env, is still needed.
11. **`pin_may_earn`** now works, off by default. Nothing to decide unless the
    household wants a PIN to earn from a shared device: `genkan pin earn on`.

## Part 3: what has been checked, and what still needs the desktop

**On the tip, `file-bank-fields-2026-10-21`, 2026-10-21, late afternoon:** the
same run again: **39 suites, 1,401 checks, none failed.** Six suites are new
since the run below (notify-api 16, publish 25, catmap 12, pack-cli 17,
schedule-cli 17, file-bank 11). Coverage: bash 67.6% of commands, 86.8% of
functions; node 85.1% of lines; all 52 verbs. Nothing left behind.

**Earlier on 2026-10-21, on `bank-year-note-2026-10-21`:** every
suite but the browser one and, this time, the voice images (it starts speech
models, and the box was short on memory), one at a time, through `tools/coverage.sh --root`: **33 suites, 1,303 checks, none failed.**
New since the first run: kid-rewards (8), and more checks in bank-import (54),
db-role (146), schema (120), portal (82), dashboard-auth (22) and demo (37).
Coverage: bash 64.3% of commands, 85.8% of functions; node 84.0% of lines;
all 52 `genkan` verbs run. No throwaway database, role or namespace was left
behind. The paragraph below is the first run, kept as it was.

**On the exact commit to merge, in a clean worktree, 2026-10-20:** every suite
but the browser one, one at a time, through `tools/coverage.sh --root`:
**33 suites, 1,251 checks passed, 1 failed.** The one failure was the test,
not the code: `adguard-seed-test` read the repo's `compose.yaml`, which needs a
`secrets.env` that a clean checkout does not have. Fixed on this branch
(19/19). Coverage: bash 64.3% of commands, 85.8% of functions; node 83.9% of
lines; all 52 `genkan` verbs run. Per suite: firewall 48, container 37,
release 42, schema 111, db-role 132, portal 64, notify 57, roles 117, schedule
63, verbs 71, bank-import 44, demo 36, earn 31, package 32, meter 34, alerts
28, iot-policy 39, quiz-cli 25, quiz-suggest 17, and the rest.

**`config/db/load.sh` against a copy of today's live database** (a read-only
dump into a throwaway database, dropped afterwards): all 36 files load, twice,
with no failure; 8 people, 39 devices, 5 jobs, 3 schedules and 249 ledger rows
before and after, and a fingerprint of every person's name, kind and active
flag identical. The new columns, `digest_runs` and the `kids_portal` role are
there afterwards. (One case that copy could not show, because the family has no
shared device today: a second load over a household WITH one printed FAILED.
Found by the backup plan's restore drill and fixed on
`backup-plan-2026-10-20`, commit `9f579e6`; merge that branch, which carries
this paper too.) (The role already exists on this Postgres server, with no login
(checked), because roles are server-wide and the test suites' grants.sql
made it.)

**The browser pass, done on the development box on 2026-10-20** (branch
`e2e-run-2026-10-20`; research/e2e-first-run-2026-10.md): `test/e2e-test.sh`
68 of 68 and `tools/screenshots.py` at 390 and 1280, light and dark, after
fixing what the first runs found, which included a dashboard crash when the
gateway is down. The tap-target estimates held. Not done: the focus ring when
tabbing, which needs a person at a keyboard.

**Still needs a person:**
- The fluent read of the two language banks (decision 1): a person, not a
  machine.

**Never exercised:** `deploy.sh` itself. It installs onto the host as root, so
no suite runs it; research/deploy-read-2026-10.md is a line-by-line reading.

## Part 4: after merging, in order

0. **First, and physical:** the kids' access point's cable back into the USB
   adapter on the Genkan box, then `genkan ap-check` and `genkan-health`. This
   is independent of the merge and the most urgent thing on the list: until it
   is done the children have no filter, no meter and no bedtime.
1. **Back up.** A hand deploy takes no snapshot (only `genkan-upgrade` does):
   `docker exec postgres pg_dump -U postgres kids_network | gzip > ~/genkan-before-merge.sql.gz`
2. **Merge**, a fast-forward of master to `camera-hub-app-2026-11-17`, the tip
   of the stack, which includes this paper.
3. **`cd dashboard && npm ci`.** pg moves to 8.23.1. Deploy does not install
   npm packages, and the portal container and kids-dashboard both run this
   folder's `node_modules`, so this goes before step 5 restarts the portal.
4. **`config/db/load.sh kids_network`.** New tables and columns, the grants.
   Proven twice over a copy of today's database (Part 3).
5. **`sudo ./deploy.sh`, not a bare `docker compose up`.** Deploy now writes
   AdGuard's seed config, `config/adguard/AdGuardHome.yaml.local`, from the
   password in secrets.env before it starts anything, and compose refuses to
   start AdGuard without that file. Deploy also: rebuilds and restarts the
   gateway (the firewall changed; the island blips for a few seconds, so do it
   at a quiet time), recreates AdGuard, the portal and the speed test on
   `node:24-slim`, installs the new scripts and the segwatch, watch and
   watch-digest timers (enabled) and the weekly digest timer (not enabled),
   and writes portal.env.
6. **`systemctl --user restart kids-dashboard`**, onto the merged code.
7. **`tools/enable-https.sh`** again, so Caddy binds the tailnet address only.
8. **`genkan-health`.** If the cable is back, all OK. If not, the new watch
   raises one urgent alert within ten minutes for the card with no cable
   signal, and segment watch warns about each child's device it sees on the
   house network. (research/deploy-read-2026-10.md predicted alerts for a
   missing card, an incomplete firewall and a safety net not live: that was
   the box on 2026-10-17; today only the cable is wrong.)
9. **`kids-portal.service`:** restart it onto the merged code, or stop and
   disable it if nothing uses it (decision 10).
10. **The public demo:** `demo/reseed.sh` FIRST, then
    `docker compose -f demo/compose.yaml up -d demo-dashboard demo-portal`. The
    new demo containers log in as `kids_app` and `kids_portal`, roles only the
    new reseed sets up; the old containers keep working through the reseed.
    The other order leaves the demo's pages unable to read their tables until
    the nightly reseed.
11. **The portal's own database role:** docs/OPERATIONS.md, "The portal's own
    database role", four steps (a password, one line in secrets.env, deploy
    again, check the postgres log for "permission denied").
12. **A notification route** (Notifications page; ntfy is simplest). Without
    one, the watch, the segment watch and the digest all stop at the dashboard.
    Then decide the digest timer (decision 6).

## Part 5: the refreshed "Waiting for Tim" text for the hivemind page

Proposed text for projects/genkan.md, to replace the section dated 16 Oct.
Not applied: the page is Tim's. (The real names that page uses for the
children and the stray rows stay on the page; they do not belong in this
public repo, so this text points at them instead.)

> ## Waiting for Tim (as at 2026-10-20)
>
> **1. Physical, and first.** The kids' network card is present but has no
> cable signal (`genkan-health`, 20 Oct), and nothing on the island has looked
> anything up since 30 Sep 10:34. Put the kids' access point's cable back into
> the USB adapter, then `genkan ap-check` and `genkan-health`. Until then the
> children are on the house network: no filter, no meter, no bedtime.
>
> **2. One branch to merge: `camera-hub-app-2026-11-17`** (149 commits
> ahead of master, a fast-forward: this paper's branch, the backup plan and the
> schema fix it found, the status docs reconciled, the browser suite's first
> run with the fixes it found, a bank's school years held together by the
> database, three PROPOSED segment-watch decisions, the PROPOSED design for a
> private digest route, a child suggesting a goal, and the PROPOSED design for
> paying for learning, and the child page's suggested grant counting
> today's grants, a bank's year note editable on the page, a route's secret
> kept off the Notifications page, two fixes to tools/publish.sh and the box's
> tailnet address taken out of a doc, tests for the address learners, a
> community shelf file that could run SQL and put markup on the dashboard,
> tests for the bedtime verbs, and a file bank's numbers and links no longer
> trusted, and a bedtime bug the live box has: out of time before bedtime
> meant online from midnight).
> The goal suggestions add a table
> (`goal_proposals`), which the reload in step 4 of "After the merge"
> (`config/db/load.sh kids_network`) creates, with its grants. The repo's `research/merge-readiness-2026-10.md`
> is the whole picture: what is in it, what to decide, what was checked, and
> the steps after, in order. Every suite but the browser one and the voice
> images passed on that commit on 21 Oct (39 suites, 1,401 checks), and load.sh was proven twice on
> a copy of the live database.
>
> Decide before merging (each changes what the children get the moment it is
> deployed):
> - **te reo next steps and Pacific neighbours**: drafts needing a fluent
>   read; get it, or remove the two files before merging.
> - **social limits** and **dinner as a clock**, the two built PROPOSED
>   decisions in DECISIONS.md: merging puts both into force.
> - **video counts both directions**: a child's YouTube limit becomes real.
>
> Decide any time after: the two PIN decisions (PROPOSED, not built), the
> weekly digest timer, the plainer "come find me" wording, a 14px floor for
> the portal's small print, the segment alert's priority, the three stray
> children rows above, and whether kids-portal.service is still needed.
>
> **3. After merging, in this order** (the paper's Part 4 has why): back up;
> merge; `cd dashboard && npm ci`; `config/db/load.sh kids_network`;
> `sudo ./deploy.sh` (deploy, not a bare compose up: it writes AdGuard's seed
> first); `systemctl --user restart kids-dashboard`; `tools/enable-https.sh`;
> `genkan-health`; restart or retire kids-portal.service; the demo:
> `demo/reseed.sh` THEN recreate its two containers; switch the portal onto
> its own role (OPERATIONS.md, four steps).
>
> **4. Add a notification route.** None is set, so nothing reaches a phone.
>
> **5. The fluent read of the two language banks.** The browser pass is done
> (68 of 68, 2026-10-20).
>
> **Nothing backs up on a schedule.** OPERATIONS.md, "Backing up and
> restoring", has a one-line nightly crontab; where the copies live is Tim's
> call.
