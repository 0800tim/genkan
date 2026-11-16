# What merging and deploying will do, read closely, 2026-10-17

`deploy.sh` has no suite of its own (`test/release-test.sh` runs it in a
throwaway clone), and Tim's merge of the waiting work runs it on the household
box. This reads it line by line without running it, checks it against the
post-merge steps on the hivemind genkan page and `docs/OPERATIONS.md`, and
tests the database half against a **copy of the live database** in a throwaway
database on the same server (a read-only `pg_dump`, never written back, dropped
afterwards).

Branch `deploy-read-2026-10-17`, on top of `portal-role-2026-10-17`.

## Two things that would have gone wrong, now fixed

**1. Loading the schema would have added three made-up children to the
family.** The post-merge steps say to run `config/db/load.sh kids_network`
first, to get the new tables. `load.sh` runs every schema file and then
`seed.sql`, and `seed.sql` inserted placeholder children `child-11`,
`child-14` and `child-16` guarded only by `ON CONFLICT (name)`. The real family
has none of those names. Run against the copy of the live database, master's
`seed.sql` added all three, **active, on the young, standard and teen tiers**.
They would have appeared on the portal's sign-in list, the dashboard, the
meter and the weekly report. The same file re-added the five starter jobs by
name, so any a parent had deleted came back. Now both go only into an empty
table; `test/schema-test.sh` loads a second time over a real-looking family
and proves nothing is added or brought back.

**2. Loading the schema a second time failed in two files.** `load.sh` over an
already-loaded database printed `FAILED schema-people.sql` ("cannot drop
columns from view") and `FAILED schema-quizbanks.sql` ("cannot drop view
quiz_bank_summary because other objects depend on it"), and ended
`schema load FAILED`. Nothing was lost (psql carries on past an error, and the
new tables were still created), but it is the wrong thing to see in the middle
of an upgrade. `people` and `device_roster` are now created by
`schema-people.sql` only when absent (later files replace them with wider
ones), and `schema-quizbanks.sql` drops the view that depends on its own before
recreating it. Against the live copy: every file loads, the family is
unchanged (8 people, 5 jobs).

Also fixed: **a deploy never restarted the portal or the speed test.** Both
run code mounted from the repo, read once at start, and `docker compose up -d`
only recreates a container whose configuration changed. A deploy that changed
only `dashboard/portal*.mjs` left the old portal serving the children. This
merge would have reached them anyway (see below), but the next one might not.
`deploy.sh` now restarts both after `up -d`. `test/release-test.sh` 42/42.

## Every host change `sudo ./deploy.sh` makes, in order

| # | Lines | What | On this merge |
|---|---|---|---|
| 1 | 10-13 | refuses without root, `config.env` or `secrets.env` | both present |
| 2 | 24-44 | Hearth-era migration: renames keys, moves `/var/lib/hearth`, removes old `kidnet-*` copies | nothing to do on this box |
| 3 | 51 | `nft -c` on `kids.nft`; refuses to deploy if it does not parse | changed (video counted both directions) |
| 4 | 54-58 | `config/adguard/seed.sh`: the AdGuard password if there is none, and the seed config with its hash in the GITIGNORED `AdGuardHome.yaml.local`. (Until 2026-10-20 the hash went into the tracked `AdGuardHome.yaml`; a box like that has it moved and the template put back.) | password exists; writes the `.local` seed from it, which compose now needs to start AdGuard |
| 5 | 67-80 | pins the database timezone from `GENKAN_TZ` | set in config.env |
| 6 | 101-117 | applies `schema-schedule.sql` and `schema-watch.sql` itself | no errors on the live copy |
| 7 | 121-131 | applies `grants.sql` (now also creates `kids_portal`, NOLOGIN) | no errors on the live copy |
| 8 | 135 | builds the gateway image | **rebuilds**: `kids.nft` changed |
| 9 | 138-169, 246 | installs 24 scripts to `/usr/local/bin`, the `kidnet` one-line shim | new: `genkan-segwatch`, `genkan-watch` |
| 10 | 170-186 | `/etc/kids-network/{config.env (0600), genkan-root, devices.conf}`, `/var/lib/genkan/releases`, the warden script | unchanged |
| 11 | 192-249 | 29 units to `/etc/systemd/system` (28 shipped, repo path rewritten in, plus the NIC warden); `daemon-reload` | new: segwatch, watch, watch-digest |
| 12 | 281-287 | writes `portal.env` (mode 600, owner of secrets.env) with the portal's three variables | new |
| 13 | 288 | `docker compose --profile island up -d` | **recreates the gateway** (new image), and with it the portal, AdGuard and the speed test, which share its network |
| 14 | after 288 | restarts the portal and speed test | new |
| 15 | 289-292 | enables the NIC warden; restarts it only after a migration | warden unchanged on this branch |
| 16 | 293-304 | enables twelve timers | new: segwatch, watch, watch-digest |
| 17 | 312 | one Tor relay fetch now; a failure never fails the deploy | |

Not touched by `deploy.sh`, by design: the parent dashboard (a user unit),
Caddy in front of it, `kids-iot-policy.timer` and `kids-summary.timer`
(installed, left off), and the database's data beyond steps 5 to 7.

## What Tim will see straight after

- **The kids' network blips.** Step 13 recreates the gateway: a few seconds
  without internet on the island while the segment guard listens. Deploy at a
  quiet time. (With the card currently missing, the island is down anyway.)
- **Alerts on the dashboard, correctly.** Within ten minutes the new watch
  raises urgent alerts for what is really broken today: the kids' network card
  missing, the firewall incomplete, the safety net not live. Segment watch
  will warn about each child's device it can see on the house network, at
  most every six hours per device. With no notification route set, none of
  this reaches a phone.
- **A 07:30 digest** the next morning, if anything has been less than right
  for half an hour (for example, no recent database copy).

## Checked against the post-merge steps

The hivemind page's steps were right in order but wrong in two details, now
corrected there:

1. Back up first: right, a hand deploy takes no snapshot.
2. `config/db/load.sh kids_network`: **would have added the three placeholder
   children and printed two FAILED lines**; safe and clean now.
3. `sudo ./deploy.sh`: right.
4. `docker restart genkan-speedtest`: **no longer needed**; deploy does it.
5. Restart the parent dashboard: right, deploy cannot (it is a user unit).
6. `tools/enable-https.sh` again: right, for the tailnet-only bind.
7. `genkan-health`: right.

One more thing worth knowing, not changed: step 4 in the table writes the
AdGuard bcrypt hash into a tracked file on a fresh install, so a new household
starts with a modified working tree and `genkan-upgrade` will refuse until it
is committed or `--allow-dirty` is given. On a public repo that hash should
never be committed. Worth moving to the AdGuard volume, as rotation already
does (docs/OPERATIONS.md).
