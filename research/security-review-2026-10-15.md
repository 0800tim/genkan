# Genkan security review, 2026-10-15

> ## Status: read this before quoting any finding below
>
> A point-in-time review. The four findings marked **FIXED** were fixed on
> branch `portal-security-2026-10-15` the same afternoon, each with a test
> that fails against the old code. Until that branch is merged and the
> dashboard and portal are restarted, the running household still has all
> four. Check `git log` before believing anything here is still open.

Scope: the two web surfaces, chosen because they changed most since the
2026-08-30 pen test (`research/pentest-2026-08-30.md`). The kids' portal
(`dashboard/portal.mjs`, `portal-me.mjs`, `portal-learn.mjs`), which every
child on the island can talk to, and the parent dashboard
(`dashboard/server.mjs`), which can press every control. Plus a look at where
parent-typed text and child-chosen names reach SQL (`bin/genkan`,
`bin/genkan-dnslog`).

Everything was tested against throwaway databases and throwaway copies of
the portal and dashboard on loopback ports. Nothing touched the live
household. The two new suites are `test/portal-test.sh` (23 checks) and
`test/dashboard-auth-test.sh` (19 checks).

## Fixed

**1. The portal's preview token leaked between concurrent requests. FIXED.**
The token check was stored in a module variable at the top of each request
and read in `whoIs()` after an `await`. A parent previewing a child from the
dashboard lent the token to any island request waiting in that gap. In the
test, 43 of 100 tokenless `?kid=` requests saw the previewed child's page,
and 58 of the parent's 100 previews were refused. Impact: read only (a
sibling seeing another child's minutes, jobs and history), and only while a
parent is previewing. It is now an argument to `whoIs()`.

**2. The PIN lockout could be bypassed with parallel guesses. FIXED.** The
lockout counted wrong PINs, then checked the PIN, then wrote the wrong one
down. Guesses sent at once all read the same count: 14 of 30 were checked
against a limit of 10. With enough parallelism the limit was close to
meaningless against a four digit PIN. Sign-ins from one address now queue.

**3. `/api/notify` was outside the dashboard's token gate. FIXED.** The gate
was a list of routes, and the one that decides where a parent's alerts are
sent was not on it (nor was a POST to `/api/stream`). With `DASH_TOKEN` set,
any device on the tailnet could still redirect alerts. The gate is now every
POST under `/api/`.

**4. Another web site could press a dashboard control. FIXED.** Without
`DASH_TOKEN`, which is the default, the tailnet was the dashboard's only
defence. (This house does set one; corrected 2026-10-16, see below.) A browser on the tailnet will carry a
cross-site form or `text/plain` POST without a CORS preflight, and
`readJson` parses a body whatever its content type says. So a page the
parent had open could, knowing the dashboard's address, unblock a child or
grant time. POSTs whose `Origin` is another site, or whose `Sec-Fetch-Site`
says `cross-site`, are now refused. The dashboard's own pages and the CLI
are unaffected. The Caddy TLS front passes the Host header through, so its
pages still match.

Two smaller ones, fixed alongside:

- **Unbounded quiz rounds.** Every quiz page held a round in memory for 45
  minutes and nothing limited how many, so a page refreshing in a loop grew
  the portal's memory without limit. Capped at 20 open rounds per child.
- **Oversized POSTs were held forever.** The body reader destroyed an
  oversized request and then waited for an `end` event that never comes.

## Checked, and sound

- **A PIN cannot earn.** A signed-in child on somebody else's device can read
  their record and cannot claim a job; nothing reaches `earn_claims`.
- **Session cookies.** HMAC over id and expiry, compared in constant time; an
  edited expiry is not a session.
- **Quiz grading.** One grading per round, cooldown and daily cap enforced on
  the server, a 1.5 second brake on POSTs per child.
- **Child-chosen text on the parent's pages.** A DHCP hostname, a vendor
  string, a lookup and an alert carrying `</script><x-genkan-probe>` are
  escaped on all 13 dashboard pages; the live page builds its rows with
  `textContent`.
- **A stranger's quiz bank.** Markup in a bank's title, prompts, choices and
  explanations is escaped on the hub, Learning home, study, quiz and result
  pages, served by a real portal.
- **SQL from text.** `bin/genkan` passes every value through a whitelist
  (`ck_name`, `ck_text`, `ck_label` and friends) that admits no quote
  character. `bin/genkan-dnslog` writes child-chosen lookups through Python's
  CSV writer and `COPY`, never into a SQL string.

## Open, and needing a decision

- ~~`DASH_TOKEN` is not set on this box.~~ **Wrong, corrected 2026-10-16:** it
  is set in `secrets.env` and the running dashboard has it. It is still the
  default for a new household to run without one, which is what finding 4
  protects. Before the 2026-10-15 fix, `/api/notify` was outside the token
  check even here.
- **The PIN lockout is per address.** A device that keeps changing its MAC
  gets a new address and ten more guesses each time. A cap per child would
  close that and would also let a sibling lock you out on purpose, so this is
  a choice, not a bug.
  **Written up 2026-10-18** as a PROPOSED decision in DECISIONS.md, "How
  many PIN guesses, and counted against what": proposed, both limits and an
  alert to a parent at the tenth wrong PIN against one child in a day.
- **A PIN's digest is fast.** Salted SHA-256 over four to eight digits:
  anyone who can read `children` can try every PIN in under a second. What
  protects a PIN is that a child cannot read the database, and
  `docs/KIDS-PORTAL.md` now says so instead of implying the digest is the
  lock. A slow hash (scrypt) would need every PIN set again.
  **Written up 2026-10-18** as a PROPOSED decision in DECISIONS.md, "A PIN
  digest a child cannot simply run through": proposed, scrypt for new PINs and
  an upgrade on the next successful sign-in, so no PIN is set again.
