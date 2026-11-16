# Security review, October 2026

Branch `security-review-2026-10`, cut from `test-coverage-2026-10-15`. Earlier
reviews this month cover the portal's and dashboard's request handling
(`research/security-review-2026-10-15.md`) and the money paths
(`research/test-coverage-2026-10-16.md`); this one covers what they did not:
exposed endpoints, secrets, dependencies, rate limits and the public demos.

**Nothing here has been run as a suite.** This box was short on memory, so the
changes were checked with `node --check`, `bash -n`, `caddy adapt`,
`docker compose config` and one hand test. Run on the desktop before merging:
`test/speedtest-test.sh` (new), `ADGUARD_PASS=... test/adguard-test.sh`,
`sudo test/container-test.sh`, `test/portal-test.sh`.

## Threat model in one paragraph

The adversary is a child on the island with years of evenings. The prize is
unlimited time, a lifted bedtime or a sibling's record. Their reach is the
gateway's DHCP, DNS, the portal on :80 and the speed test on :8877, and any
host service on the same wifi if the box itself joins the kids' network.
Second adversary: the internet, which reaches only the two public demos
through a Cloudflare tunnel to loopback ports. Third: other code on this
shared box, which runs as the same Unix user.

## Fixed on this branch

1. **The speed test could spend the household's connection.** Any island
   device, even one cut off, could call `/internet`, and each call made the
   gateway fetch 25 MB from the internet; streams ran as long as the client
   liked. Now one fetch at a time and one per two minutes (others get the last
   answer, marked cached), streams end after 60 s, 32 connections at most.
   `speedtest/server.mjs`, `test/speedtest-test.sh`.
2. **The portal container held secrets it never uses**: the AdGuard admin
   password (AdGuard's API is on 127.0.0.1:3000 in the namespace the portal
   shares) and `DASH_TOKEN`. They are now blanked in `compose.yaml`; the portal
   keeps only `KIDS_DB_URL_DOCKER`. Takes effect when the portal is recreated.
3. **The dashboard's HTTPS front listened on every interface.** Only UFW kept
   `:8443` off the house LAN, and off the kids' wifi whenever this box had a
   card joined to it. `tools/enable-https.sh` now writes `bind <tailnet IP>`.
   The live Caddyfile still lacks it: re-run the script, or add
   `bind <tailnet IP>` (this box's own, from `tailscale ip -4`) and restart `genkan-dashboard-tls`.
4. **The AdGuard password was on a command line every minute**
   (`curl -u` in `bin/genkan-adguard`); `/proc` has no `hidepid`, so every
   user could read it. Now passed through the environment, as the rest of the
   script already did. Honest limit: every client on this box runs as `timt`,
   which can read `secrets.env` anyway.

## Open, needs Tim

1. **The portal and the parent dashboard share one database role,
   `kids_app`** (highest priority). A compromised portal could delete
   bedtimes, edit children, redirect alerts, switch on the outbound AI note
   and set budgets. No injection was found, so this is defence in depth, but
   the portal is the one thing the children can reach. A minimal
   `kids_portal` role was mapped table by table (below). **Wired in on
   2026-10-17** (branch `portal-role-2026-10-17`): the role is in
   `config/db/grants.sql`, the portal uses it when `KIDS_PORTAL_DB_URL_DOCKER`
   is set and falls back to `kids_app` otherwise, `test/portal-test.sh` runs
   as it, and `test/db-role-test.sh` proves what it cannot do. **Still
   inactive** until a household gives the role a password
   (docs/OPERATIONS.md, "The portal's own database role"). The draft below
   missed five read grants: views run with their owner's rights, but the SQL
   functions inside `schedule_next` and `blocked_device_ips` run with the
   caller's, so the role also needs SELECT on the three schedule tables,
   `people` and `device_sweeps`. The portal swallowed the errors, so no page
   check failed; the postgres log showed them.
2. ~~`DASH_TOKEN` is not set on the live box.~~ Wrong: it is set (checked
   2026-10-16 in the running dashboard's environment, value not read). The
   2026-10-15 review said otherwise and has been corrected.
3. ~~**The public demo dashboard connects as the `postgres` superuser**~~
   **Done on branch `demo-harden-2026-10-17`:** the dashboard is `kids_app`,
   the portal `kids_portal`, each visitor has a POST budget in demo mode only,
   and five control handlers that read a body of any size now stop at 64 kB.
   The demo portal has the same budget since 2026-10-20 (branch
   `demo-portal-budget-2026-10-20`).
   test/demo-test.sh, 30 checks. Tim: reseed, then recreate (demo/README.md).
   It said: the demo
   accepts writes from anyone (deliberate, reset nightly at 03:40). Nothing
   limits how much is written in a day, and the database volume shares a disk
   with other clients' sites. Suggest: connect as `kids_app` (the reseed
   already creates it) and a per-visitor POST limit in demo mode keyed on
   `cf-connecting-ip`, which only the demo should trust.
4. **`kids-portal.service`**, the pre-deploy host copy of the portal, still
   runs on the tailnet (:8890) with the whole `secrets.env`. If nothing uses
   it, stop and disable it.
5. ~~Make the portal's environment an allow-list.~~ **Done 2026-10-17:**
   `deploy.sh` writes `portal.env` from `secrets.env` with only the portal's
   three variables, and `compose.yaml` gives the portal that file instead.

## Checked and sound

- **Dependencies:** `npm audit --omit=dev` in `dashboard/`: 0 advisories. The
  only dependency is `pg` 8.23.0. No Python packages, so pip-audit does not
  apply. AdGuard is pinned to `v0.107.79`; the gateway is `debian:trixie-slim`.
- **Island firewall input:** only DHCP, DNS, :80, :8877 and ping reach the
  gateway; AdGuard's :3000 and everything else is dropped.
- **Host listeners:** the dashboard (:8899), speed test copy (:8877) and
  portal copy (:8890) bind the tailnet address; AdGuard's UI, Postgres and the
  demos bind loopback; UFW denies incoming by default.
- **Demos:** reachable only through the tunnel to 127.0.0.1:9275 and :9276,
  in their own database and network, no docker socket, no `bin/`, and
  `GENKAN_DEMO=1` stops every shell-out.
- **Secrets on disk:** `secrets.env` is mode 600 and gitignored.

## Draft: the `kids_portal` role

Derived from every SQL statement the portal process can run (portal.mjs,
portal-me.mjs, portal-learn.mjs, badges.mjs, and the four analytics.mjs
functions it imports). Not loaded anywhere yet.

```sql
CREATE ROLE kids_portal NOLOGIN;
GRANT USAGE ON SCHEMA public TO kids_portal;
GRANT SELECT ON children, policies, claim_settings TO kids_portal;
GRANT SELECT, UPDATE (child_id, claim_pending) ON devices TO kids_portal;
GRANT SELECT, INSERT ON device_claims, portal_settings, portal_pin_attempts TO kids_portal;
GRANT SELECT, INSERT, UPDATE (bonus_min) ON time_ledger TO kids_portal;
GRANT SELECT, INSERT ON time_events TO kids_portal;
GRANT INSERT ON block_events TO kids_portal;
GRANT SELECT, UPDATE (blocked, speed, since, set_by) ON category_state TO kids_portal;
GRANT SELECT ON time_remaining, child_day_usage, category_usage, goals, alerts,
  blocked_device_ips, dinner_state, house_state, slow_lane_children,
  slow_settings, schedule_next TO kids_portal;
GRANT SELECT ON quiz_banks, quiz_bank_questions, quiz_bank_summary,
  earn_settings_effective, quiz_packages, quiz_settings,
  task_offer_effective, board_settings TO kids_portal;
GRANT SELECT, INSERT ON earn_claims, quiz_rounds, quiz_answers,
  child_badges, quiz_study_visits TO kids_portal;
GRANT USAGE ON SEQUENCE time_events_id_seq, block_events_id_seq, quiz_rounds_id_seq,
  earn_claims_id_seq, device_claims_id_seq, portal_pin_attempts_id_seq,
  child_badges_id_seq, quiz_study_visits_id_seq TO kids_portal;
-- plus GRANT CONNECT in grants.sql's DO block, beside kids_app and kids_agent
```

## Round two: the code written after the October reviews (2026-10-17)

Read: bin/genkan-watch, kids-watch.service and kids-watch-digest.service with
their timers, config/db/schema-watch.sql, the watch heartbeat in
dashboard/version.mjs, bin/genkan-segwatch, tools/screenshots.py and
tools/a11y-check.py. The question for each was where text a child controls
(a DHCP hostname, a lookup, a packet on the kids' wire) could reach SQL, an
alert, or a parent's lock screen.

### Fixed on branch security-watch-2026-10-17

1. **A DHCP server on a child's device could hide from the segment watch by
   using the gateway's address.** genkan-segwatch left out "our own" DHCP
   replies with `not src host <gateway address>`. An address is only a claim:
   a laptop on the kids' wire can send as 192.168.60.1 in one line, and its
   DHCP offers to the other children were then never heard. That is the one
   thing the watch exists to hear, and a rogue DHCP server can hand siblings a
   different gateway and read their traffic. The filter now leaves out a reply
   only when both the address and the kids card's hardware address are ours,
   and the watch refuses to run if it cannot read that hardware address.
   test/container-test.sh has the check ("a DHCP server on a child's device
   using the gateway's address is still heard"): it failed on the old filter
   (quiet wire, 0 alerts) and passes now, 37 of 37.
2. **docs/NOTIFICATIONS.md said the self-harm alert is the only category at
   priority 5** (the one that shows in do-not-disturb). `segment` and `watch`
   are priority 5 as well. The doc now says so.

### Open, needs Tim

3. **A child can make a parent's phone ring through do-not-disturb, once an
   hour.** Any device on the kids' wire that sends a DHCP-shaped packet raises
   an urgent `segment` alert at priority 5. That is by design (a real second
   router is serious), and the alert names the address it came from, so the
   parent can see which device did it. If that is too easy to abuse at 3am,
   the options are to drop `segment` to priority 4 (urgent, but it respects
   do-not-disturb) or hold it in quiet hours. Tim's call; nothing changed.
   (2026-10-20: written up as a PROPOSED decision in DECISIONS.md, "A child
   can ring a parent's phone through do-not-disturb". Note the address the
   alert names is the IP in the packet, which the sender chooses.)
4. **The same packet at gateway start-up keeps the island down.** The start-up
   guard in gateway/entrypoint.sh fails closed on any `udp src port 67`, as it
   should with nothing serving yet. A child who sends one during a restart
   keeps the kids' network off until it is restarted again. That fails in the
   safe direction (no unfiltered internet), and the gateway raises its own
   alert. Recorded, not changed.
   (Corrected 2026-10-20: not "until it is restarted again". After a trip the
   guard waits 60 seconds and listens again, so one packet costs about a
   minute; keeping the island down takes a sender left running. PROPOSED
   decision in DECISIONS.md, "A packet at start-up can keep the kids' network
   off".)

### Checked and sound

- **No child-controlled text reaches the watch.** Every headline and detail
  genkan-health emits is built from counts, ages, unit and container names,
  never from a hostname, a lookup or a child's name. The watch adds route names
  (a parent's) and a route's last error, which genkan-notify has already
  scrubbed of the target and token.
- **SQL in the watch:** every value goes through `lit()` (quotes doubled, NUL
  stripped) into SQL fed on stdin, never on a command line. Numbers from the
  environment are checked against a pattern before use.
- **SQL in the segment watch:** the house-network MACs pass a strict pattern
  before they are quoted; device ids pass `^[0-9]{1,9}$`; the alert text is
  assembled inside SQL from `devices.label`, which only a parent sets (the
  portal and device claiming never write a label). The tcpdump line quoted in a
  `segment` alert is a `-q` header line, cut to 160 characters with quotes and
  backslashes removed.
- **The lock screen:** `watch`, `watch-digest` and `watch-clear` never name a
  child (`name_ok` false) and their detail is about the box. `house-lan` names
  the child and the device by design (it is about network setup, not
  browsing), as docs/NOTIFICATIONS.md lists.
- **The heartbeat file:** written by root to /var/lib/genkan, which is root's
  and mode 755 on this box, so nobody else can plant a link at the `.tmp` path.
  The footer only reads its modification time, and every string it prints
  (version, health headlines) is HTML-escaped.
- **The units** run as root with config.env only, which is what genkan-health
  and systemctl need. They change nothing in the household.
- **tools/screenshots.py and tools/a11y-check.py** are not installed, fetch
  pages with GET only, and are documented as for dev servers. Nothing to fix.
