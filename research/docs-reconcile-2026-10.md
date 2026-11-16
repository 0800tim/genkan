# The status docs, reconciled with the code, 2026-10-20

ROADMAP.md, README.md, LEARN-TO-EARN.md's "What is built" table and
docs/LEARNING.md's "What is built" table, each checked against the code on the
stack's tip and corrected. Branch `docs-reconcile-2026-10-20`, in a separate
worktree, docs only. The brief named `bank-import-2026-10-18` as the base; it
is off the current tip (`backup-plan-2026-10-20`) instead, because these docs
must describe what will actually merge, and thirteen commits have landed on
`bank-import-2026-10-18` since.

**"What the stack holds" versus "only on a branch."** Every local branch is now
inside master or the stack (checked with `git merge-base --is-ancestor` for
each), so nothing these docs describe exists only on a side branch any more.
The branches they named as "waiting to be merged" (`tor-counter-alerts`,
`social-minutes-count`, `kid-sees-own-goals`, `digest-delivery-2026-10-18`,
`bank-import-2026-10-18`, `bank-years-2026-10-20`,
`bank-years-editor-2026-10-20`) are all in the stack, so the docs now say
"built". What they still distinguish is **built but not yet in force**: the
social limit (its decision is PROPOSED), the weekly digest timer (off), the
AI note (off), the two draft language banks (waiting for a fluent read).

## What changed, and the evidence

| Claim | Was | Now | Checked against |
|---|---|---|---|
| Test suites | "Nine" (ROADMAP), "Twenty-two suites and over nine hundred checks" (README) | 34 suites, over 1,250 checks; the browser one never run | `ls test/*-test.sh` (34); the 33 suites that need no browser, run together on 2026-10-20, all passed |
| Category domains, services | "about 175", "30 services over 103 domains" | 232, and 64 over 163 | a fresh `config/db/load.sh` into a throwaway database |
| The reading list | "around 40" (ROADMAP, README twice, LEARN-TO-EARN, LEARNING) | about 50 | 51 `always_allow` rows with `scope='learn'` on a fresh load |
| Vendor cloud lists | "a handful of brands" | 24 brands | `count(DISTINCT vendor) FROM vendor_clouds` on a fresh load |
| Tor attempt alerts | "on branch, waiting to be merged" | built, in the built list | `bin/genkan-alerts` reads and flushes `tor_dev` and raises one `tor` alert per child per day |
| Social metering | "nothing counts social minutes; the fix is on a branch" | built; the decision still PROPOSED, so the limit starts biting on deploy | `bin/genkan-servicemeter`: one social minute for a minute active on any social service |
| A child's own goals | "on branch, not merged" | built (`/me`); a child cannot propose one | dashboard/portal-me.mjs |
| The Learning home | "in progress" (ROADMAP, LEARNING twice) | built, `/learn` | dashboard/portal-learn.mjs; LEARN-TO-EARN already said so |
| A parent setting a child's year | "in progress" (LEARNING) | partly: a "Year N" note or the age; no year field, no country setting | `kidYear()` in dashboard/portal-learn.mjs |
| The AI child summary | "being built on another branch" (LEARNING) | built, off by default | `bin/genkan-kid-summary`, dashboard/kid-summary.mjs, `kids-summary.timer` (installed, not enabled), `test/ai-summary-test.sh` |
| The AI summary and the DNS log | "The DNS log is never part of it" (LEARNING) | **corrected**: the brief carries DNS counts by kind and the top three domains per kind | `aiBrief()` in dashboard/kid-insights.mjs; PRIVACY-CHARTER.md already said so |
| Bulk import, bank years | "on branch ..." | built | dashboard/earn.mjs `bankImportApi`, `test/bank-import-test.sh` |
| Dashboard bank writing | "one question at a time" | a question at a time, or imported whole, with subject and years | the same |
| te reo Māori | "a single beginners bank" (ROADMAP, README, LEARN-TO-EARN) | two, the second a draft; plus the Pacific neighbours draft | `portal/quizzes/te-reo-*.json`, `pacific-neighbours.json` (commit `20c7e10`) |
| Voice assistant | "designed, not built" | the three off-the-shelf services run and are tested; Genkan's two pieces and the wake word are not | voice/compose.yaml, `test/voice-images-test.sh`; `speakerid/` and `agent/` have no Dockerfile |
| Device claiming | "5 packet-level checks" | the checks described rather than counted | `test/firewall-test.sh` has three claim checks (an unclaimed device loses the internet, keeps the safety net, gets it back when claimed); five could not be found |

Also confirmed true as written: 45 banks and 2,241 questions (so "over 40" and
"more than 2,000" stand), every one of the 2,241 with an explanation; maths has
a bank per year band; the house board and device claiming are off by default
(`board_settings.enabled` false, `claim_settings.mode` 'off' on a fresh load);
no tutor table, no `genkan tutor` verb, no age-band prompt files and no `notes`
package kind exist (so those "not built" rows stand); the Pacific bank is
filed under social sciences, so "languages beyond te reo have nothing" stands.

## Claims not verified here

- **The two public demos** (ROADMAP and README): that `demo.genkan.nz` and
  `quiz-demo.genkan.nz` are up. Not fetched; CLAUDE.md says both run.
- **"Per-service byte accounting ... measured from real firewall counters"**:
  the meter's design says so (METERING.md, `bin/genkan-servicemeter`); not
  traced to the counters for this pass.
- **The household IoT layer's "39 packet-level tests"**: `test/iot-policy-test.sh`
  has 39 checks and passed today; that all 39 are packet-level was not read
  check by check.
- **README's household-layer and "surprising" sections** (smart home separate,
  a camera can push out and nothing can reach in): not re-traced; no edits.
- **The install-time estimates** ("closer to a couple of hours") and the
  "Half an hour" list: an estimate, not checkable from code.
- **"Every New Zealand learning area has at least one bank"**: the subjects on
  the tip are english, maths, science, social sciences, technology, arts,
  health and PE, and languages, which is all eight; whether each bank's
  subject is the right one was not judged.

## For Tim

1. **The AI child summary names domains to the model**, up to three per kind,
   and the kinds include "risky" (VPN, Tor, adult, gambling, drugs, weapons)
   and "other", where an allowed lookup of something on the watch list, such as
   a self-harm forum, falls (the self-harm category has no kind of its own in
   `KIND_OF`, dashboard/kid-insights.mjs). It is off by default, the charter
   says it plainly, and the parent sees the exact JSON before it is sent. But
   the rest of Genkan is careful never to name such a site even on a parent's
   own lock screen, and `genkan-quiz-suggest` now leaves the watch list out of
   what it hands an agent. Leaving `flag_domains` matches out of
   `top_domains_by_kind` would be a small code change; whether to make it is a
   privacy call, so this branch only corrects the docs.
2. Nothing else here needs a decision: the docs now say what the stack holds.
