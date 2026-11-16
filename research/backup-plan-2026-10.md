# A backup plan for Genkan, 2026-10-20

A plan, for Tim to choose from. Nothing in it is installed: no unit, no cron
entry, no copy of any secret. Branch `backup-plan-2026-10-20` (off the stack's
tip, `merge-readiness-2026-10-20`, rather than `bank-import-2026-10-18`, so
there is still one branch to merge), written in a separate worktree. The live
database was not touched: every test below ran against throwaway databases
built from the schema and the made-up demo family.

## The short answer

- **On this box, the family's data is already backed up every night**, by
  the host, not by Genkan. the host's own `pg-backup` timer (02:30) dumps every
  database in the shared Postgres instance, `kids_network` among them, plus
  the server-wide roles, keeps 7 daily, 4 weekly and 6 monthly copies in
  `/srv/backups/postgres/instance/`, and sends them off the box to R2,
  encrypted with age to a key only Tim holds (hivemind runbook
  `decrypt-age-backups`). the host's own `config-backup` timer (02:15) takes this
  repo's whole folder, because it has no git remote: `secrets.env`,
  `config.env` and the AdGuard seed go with it, encrypted the same way, along
  with the systemd units. Both last ran on 2026-10-20 and succeeded.
- **"Nothing backs up on a schedule" is true of Genkan the product**, not of
  this box: a household that installs Genkan gets no backup unless it runs
  `genkan-upgrade`, and the crontab line docs/OPERATIONS.md offered had two
  flaws that would have lost the backups quietly (below; fixed on this branch).
- **What nothing on this box keeps:** AdGuard's two Docker volumes, and
  `/var/lib/genkan` (the upgrade snapshots and the dashboard's TLS key).
- **No restore of the household's data has been drilled** that this plan
  could find a record of.
- **The watch cannot see the host's copies.** Once the stack is deployed,
  `genkan-watch` would say "There is no copy of Genkan's database" every
  morning while a nightly copy exists. One line in `config.env` fixes that
  (Part 5).

## Part 1: what must be kept

| What | Where | Can it be rebuilt? | On this box, kept by |
|---|---|---|---|
| The database `kids_network`: children, devices, the time ledger, quiz results, alerts, the audit trail, `dns_log` | the shared Postgres container | **no** | host, nightly, off-site |
| Genkan's roles: `kids_app` (a login, its password in `secrets.env`), `kids_agent`, and `kids_portal` once the portal is switched onto it | server-wide, so in **no** single-database dump | yes: `kids_app` from `secrets.env`, the other two by `config/db/grants.sql` | host (globals file) |
| `secrets.env`, by key name only: `ADGUARD_PASS`, `ADGUARD_URL`, `ADGUARD_USER`, `DASH_TOKEN`, `KIDS_DB_URL`, `KIDS_DB_URL_DOCKER` (and `KIDS_PORTAL_DB_URL_DOCKER` after the role switch) | repo folder, gitignored | partly: new passwords can be made, but every place they are used must then be re-synced | host config backup |
| `config.env`, by key name only: `GENKAN_AUTHOR`, `GENKAN_PUBLIC_DIR`, `GENKAN_TZ`, `KIDS_GW_IP`, `KIDS_IFACE`, `KIDS_NIC_MAC`, `KIDS_SSID`, `KIDS_SUBNET`, `UPLINK_IFACE` | repo folder, gitignored | yes, by hand, from the hardware | host config backup |
| Files written FROM those two: `portal.env`, `config/adguard/AdGuardHome.yaml.local`, `/etc/kids-network/config.env` | repo folder, `/etc` | yes: `deploy.sh` writes all three again | (not needed) |
| AdGuard's live config, volume `genkan_adguard-conf`: clients, filtering rules, static leases, the admin password's hash | Docker volume | mostly: the seed, `genkan-adguard apply`, `genkan-adguard-clients` and `genkan-adguard-leases` rebuild it; the household's own hand-tuning in AdGuard's UI does not come back | **nothing** |
| AdGuard's work volume, `genkan_adguard-work`: the query log and the DHCP lease table | Docker volume | the query log is mirrored into `dns_log`; a lost lease table means devices take new addresses until the next device scan | **nothing** |
| `/var/lib/genkan`: `releases/` (the upgrade snapshots), `tls/` (the dashboard's HTTPS certificate and key), the Tor list, the health cache | host disk, root | yes, except the snapshots themselves: `tools/enable-https.sh` makes a new certificate, the Tor list is fetched daily | **nothing** |
| Units that live on the box and not in the repo: `kids-dashboard.service` and `genkan-dashboard-tls.service` (user units), the demo's units, `~/.cloudflared/config-genkan.yml` | home directory | by hand | host config backup |
| The demo database | its own container | yes: it is rebuilt every night | (not needed) |

## Part 2: the draft nightly job

For a household with no host backup, and on this box as the second,
independent path the host backup itself asks for ("two independent paths beat
one", `/data/infra/scripts/backup-instance.sh`). One script and two units.
Tested on 2026-10-20 against throwaway databases (Part 4); nothing installed.

### `bin/genkan-backup` (draft)

```bash
#!/usr/bin/env bash
# genkan-backup: one verified copy of the household's Genkan data, kept
# grandfather-father-son.
#
#   genkan-backup            make tonight's copy, then prune (kids-backup.timer)
#   genkan-backup --list     what is kept, newest first
#
# Copies: the database (pg_dump custom format) and AdGuard's config volume.
# Never the secrets: secrets.env and config.env go wherever Tim keeps secrets,
# by hand, because a backup that holds the passwords to the thing it backs up
# hands both to whoever finds it.
set -euo pipefail
umask 077
PG_CONTAINER="${PG_CONTAINER:-postgres}"
DB="${GENKAN_DB:-kids_network}"
DEST="${GENKAN_BACKUP_DIR:-/var/backups/genkan}"
ADGUARD_VOLUME="${GENKAN_ADGUARD_VOLUME:-genkan_adguard-conf}"
KEEP_DAILY="${GENKAN_KEEP_DAILY:-14}"; KEEP_WEEKLY="${GENKAN_KEEP_WEEKLY:-8}"; KEEP_MONTHLY="${GENKAN_KEEP_MONTHLY:-12}"
TZ_NAME="${GENKAN_TZ:-Pacific/Auckland}"
for v in "$KEEP_DAILY" "$KEEP_WEEKLY" "$KEEP_MONTHLY"; do [[ "$v" =~ ^[0-9]{1,3}$ ]] || { echo "genkan-backup: keep counts are whole numbers" >&2; exit 2; }; done
install -d -m 0700 "$DEST"

if [ "${1:-}" = --list ]; then ls -1t "$DEST" | grep -E '^genkan-[0-9]{4}-[0-9]{2}-[0-9]{2}\.dump$' || echo "(none yet)"; exit 0; fi

# The day in the household's timezone, by name, so the newest copy is the
# newest by name whatever the box's clock thinks local time is.
day="$(TZ="$TZ_NAME" date +%F)"
out="$DEST/genkan-$day.dump"
tmp="$DEST/.genkan-$day.dump.partial"
trap 'rm -f "$tmp" "$tmp.toc" "$DEST/.adguard-$day.tgz.partial"' EXIT

# 1. The dump. No pipe: pg_dump's own exit status is the one set -e sees, so a
#    failed dump fails the unit instead of leaving a small, valid, empty file.
docker exec "$PG_CONTAINER" pg_dump -U postgres -Fc "$DB" </dev/null > "$tmp"

# 2. Read it back before trusting it: the archive must list the tables a
#    household cannot do without, with their data.
docker exec -i "$PG_CONTAINER" pg_restore --list < "$tmp" > "$tmp.toc"
for t in children devices time_ledger time_events category_state quiz_rounds; do
  grep -qE "TABLE DATA public $t " "$tmp.toc" || { echo "genkan-backup: the dump has no data for $t; keeping yesterday's copies untouched" >&2; exit 1; }
done
mv -f "$tmp" "$out"
echo "genkan-backup: $out ($(du -h "$out" | cut -f1))"

# 3. AdGuard's live config (clients, rules, static leases, its admin hash).
#    It can be rebuilt from the database and the seed, but not in a minute.
if docker volume inspect "$ADGUARD_VOLUME" >/dev/null 2>&1; then
  docker run --rm -v "$ADGUARD_VOLUME:/c:ro" debian:trixie-slim tar czf - -C /c . > "$DEST/.adguard-$day.tgz.partial"
  mv -f "$DEST/.adguard-$day.tgz.partial" "$DEST/adguard-conf-$day.tgz"
fi

# 4. Prune, ONLY now that tonight's copy has been read back. Keep the newest
#    KEEP_DAILY days, then the newest copy in each of KEEP_WEEKLY ISO weeks and
#    KEEP_MONTHLY months before that. By the date in the name, never by mtime.
python3 - "$DEST" "$KEEP_DAILY" "$KEEP_WEEKLY" "$KEEP_MONTHLY" <<'PY'
import datetime, os, re, sys
d, kd, kw, km = sys.argv[1], *map(int, sys.argv[2:5])
days = sorted({m.group(1) for f in os.listdir(d) if (m := re.fullmatch(r"(?:genkan|adguard-conf)-(\d{4}-\d{2}-\d{2})\.(?:dump|tgz)", f))}, reverse=True)
keep, weeks, months = set(days[:kd]), set(), set()
for s in days[:kd]:
    dt = datetime.date.fromisoformat(s); weeks.add(dt.isocalendar()[:2]); months.add(s[:7])
for s in days[kd:]:
    dt = datetime.date.fromisoformat(s); w = dt.isocalendar()[:2]
    if w not in weeks and len(weeks) - len({datetime.date.fromisoformat(x).isocalendar()[:2] for x in days[:kd]}) < kw:
        keep.add(s); weeks.add(w); months.add(s[:7]); continue
    if s[:7] not in months and len(months) - len({x[:7] for x in days[:kd]}) < km:
        keep.add(s); months.add(s[:7])
for f in os.listdir(d):
    m = re.fullmatch(r"(?:genkan|adguard-conf)-(\d{4}-\d{2}-\d{2})\.(?:dump|tgz)", f)
    if m and m.group(1) not in keep:
        os.remove(os.path.join(d, f)); print(f"genkan-backup: pruned {f}")
PY
```

### `config/systemd-network/kids-backup.service` (draft)

```ini
[Unit]
Description=Genkan backup: tonight's verified copy of the database and AdGuard's config
After=docker.service
Requires=docker.service
# A failure retries at most three times in two hours, then stays failed for
# genkan-watch to report, rather than retrying all night.
StartLimitIntervalSec=2h
StartLimitBurst=3
[Service]
Type=oneshot
EnvironmentFile=-/srv/projects/internal/kids-network/config.env
ExecStart=/usr/local/bin/genkan-backup
UMask=0077
Nice=10
IOSchedulingClass=idle
# The shared-box guide's rule 5 (Restart=always, RestartSec=5) is for units
# that run all the time. This one runs and ends, and systemd refuses
# Restart=always on a oneshot ("isn't allowed for Type=oneshot services.
# Refusing.", checked with systemd-analyze verify). on-failure retries a
# failed night, after a gap long enough for a busy disk to calm down.
Restart=on-failure
RestartSec=15min
TimeoutStartSec=30min
```

### `config/systemd-network/kids-backup.timer` (draft)

```ini
[Unit]
Description=Genkan backup, nightly
[Timer]
# 03:05: after the host's own Postgres backup (02:30), before the nightly prune
# (03:20, which deletes old dns_log rows: back them up first) and the demo
# reseed (03:40). Persistent, so a box that was off at three makes the copy
# when it comes back.
OnCalendar=*-*-* 03:05:00
Persistent=true
RandomizedDelaySec=5min
[Install]
WantedBy=timers.target
```

Both units pass `systemd-analyze verify` (checked 2026-10-20 on scratch
copies; nothing installed). Installed the way every other Genkan unit is: `deploy.sh` would gain
`install -m 0755 bin/genkan-backup /usr/local/bin/` and two `unit` lines, and,
like the AI note and the weekly digest, leave the timer **disabled** until a
parent says where copies live. It is started, stopped and restarted by its
name only (`systemctl start kids-backup.service`), never by a process pattern,
per hivemind guides/shared-box-process-hygiene.md. `genkan-watch` would gain
`("kids-backup", 2 * 86400, "warn")` in its job list, so a backup that has
stopped running is in the morning digest.

## Part 3: retention

**14 daily, then the newest copy in each of 8 ISO weeks, then the newest in
each of 12 months: 34 copies reaching back a year.** Tested with 501 fake
nightly copies, 2025-06 to 2026-10: 34 kept, exactly that shape. Pruning goes
by the date in the file name, never by modification time, and only after
tonight's copy has been read back, so a dump that stops working can never
clean away the good ones.

Size: tonight's dump of a test household of demo size was 448 KB; a plain
gzip dump of the live database on 2026-10-20 was 752 KB. Call it 1 MB a
night: 34 copies are well under 50 MB, with the AdGuard tars. Almost all of it
is `dns_log`, which the household's own retention rules already bound.

The host keeps 7 / 4 / 6 (about six months); this keeps about a year, on
purpose: the two paths disagreeing about how far back is fine.

## Part 4: where the copies could live (Tim chooses)

| Where | Survives | Does not survive | Cost, and the catch |
|---|---|---|---|
| **1. The same disk**, `/var/backups/genkan` (the draft's default) | a bad upgrade, a mistaken delete, a schema change gone wrong | the disk, the box, the house | free. The fastest restore. |
| **2. The host's off-site backup** (already running) | the disk, the box, the house | losing Tim's age private key | already paid for. **The children's records leave the house**, encrypted, to a key that is never on the box. docs/OPERATIONS.md says the household's data "should never leave the house without a good reason"; disaster recovery, encrypted, may be that reason, but it is the family's call, not this plan's. If the answer is no, the host's owner can leave `kids_network` out of the off-site leg. |
| **3. A USB disk on the box** | a failed system disk | theft, fire, a power surge through the box | a disk. Needs mounting by label, and the timer would need to notice a missing disk rather than fill the system disk instead. |
| **4. Another machine in the house** (the desktop, or a laptop), pulling over the tailnet | the box | the house | a pull job on that machine, read-only access to `/var/backups/genkan`, and a machine that is on at night. Keeps the data in the house. |
| **5. An offline copy**, a USB stick in a drawer, monthly | ransomware on the box | being forgotten | a habit. The monthly copy from 1 is the one to take. |

**Suggested:** 1 (the draft job, for quick undo), and 2 as the off-site leg,
once Tim has decided the encrypted copy may leave the house, or 4 if it may
not. Whatever is chosen, point the watch at it (Part 6) and drill it (Part 5).

## Part 5: the restore drill

Quarterly, and after any change to the schema or the backup job. Always into a
**throwaway** database, never `kids_network`: the point is to prove the copy
is good without risking the thing it copies.

```bash
D=genkan_restore_drill_$(date +%Y%m%d)
DUMP=/var/backups/genkan/genkan-YYYY-MM-DD.dump            # or the host's copy:
# DUMP=/srv/backups/postgres/instance/<run>/kids_network.dump   (root only)

# 1. Restore it.
docker exec -i postgres psql -U postgres -c "CREATE DATABASE $D"
docker exec -i postgres pg_restore -U postgres -d "$D" --no-owner --exit-on-error < "$DUMP"

# 2. Is it the household? People, devices, a ledger that reaches the night of
#    the dump, and lookups up to then.
docker exec -i postgres psql -U postgres -d "$D" -c "
  SELECT (SELECT count(*) FROM children)    AS people,
         (SELECT count(*) FROM devices)     AS devices,
         (SELECT max(day) FROM time_ledger) AS ledger_to,
         (SELECT max(ts)  FROM dns_log)     AS lookups_to,
         (SELECT max(ts)  FROM time_events) AS events_to"

# 3. Does it fit the code that is running? The schema loads over it with no
#    FAILED line, and the CLI reads it as its own role.
config/db/load.sh "$D"
GENKAN_DB="$D" genkan time

# 4. Gone again.
docker exec -i postgres psql -U postgres -c "DROP DATABASE $D"
```

**Tested 2026-10-20**, on a test household (the demo family), not the real
one: the dump made by the draft job restored with no error, every table came
back with the same row count, a fingerprint of every person matched, and
`genkan time` read it as `kids_agent`. Step 3 found a real bug the first time:
`load.sh` over a household with a device filed as shared reported FAILED
(`schema-appliance.sql` narrowed the device categories that a later file had
widened). Fixed on this branch (`9f579e6`); the drill now loads cleanly, twice.

**From the off-site copy**, the drill is on Tim's laptop, never on the development box,
because the age private key must never be on the box: hivemind runbook
`decrypt-age-backups` ("Database dumps are `.sql.gz.age`" there, and the
instance backup's `.dump` files decrypt the same way), then steps 1 to 4 into a
throwaway Postgres on the laptop.

**A real restore onto a new box**, in order: install and `deploy.sh` as for a
new household; create `kids_app` with the password from `secrets.env`'s
`KIDS_DB_URL` before the restore, so the dump's grants have someone to apply
to; `pg_restore` as in step 1 but into `kids_network`; `config/db/grants.sql`
(it recreates `kids_agent` and `kids_portal`, and re-grants everything); the
database timezone (`ALTER DATABASE kids_network SET timezone = ...`);
`kids_portal`'s password again if the portal was switched onto it; AdGuard's
volume from its tar if there is one (`docker run --rm -v
genkan_adguard-conf:/c -v "$PWD:/b" debian:trixie-slim tar xzf
/b/adguard-conf-YYYY-MM-DD.tgz -C /c`, with AdGuard stopped); then
`genkan-health`. Do not use `pg_dumpall --globals-only` for Genkan's roles on
this box: the Postgres server is shared, and that file carries every other
project's password hashes too. The host's backup keeps it, as credential
material, for restoring the whole box.

## Part 6: the watch, and these copies

`genkan-watch` warns when it can find no recent copy, but it looks only where
Genkan itself writes: `GENKAN_BACKUP_GLOBS`, by default
`/var/lib/genkan/releases/*/db.sql.gz /var/backups/genkan-*.sql.gz`. On this
box, once the stack is deployed, it would warn every morning that there is no
copy while the host makes one nightly. One line in `config.env` (gitignored,
so on the box only) points it at every copy there is:

    GENKAN_BACKUP_GLOBS="/var/lib/genkan/releases/*/db.sql.gz /var/backups/genkan-*.sql.gz /var/backups/genkan/genkan-*.dump /srv/backups/postgres/instance/*/kids_network.dump"

The watch runs as root, so it can see the host's root-only folder. Two
follow-ups worth making to the watch itself, not done here: it judges a copy
by its age alone, so an empty file looks like a fresh backup (it should also
want a size above a few kilobytes); and it cannot see an off-site copy at all,
which is the host's job to report.

## Part 7: docs/OPERATIONS.md, "Backing up and restoring", cross-checked

- **The nightly crontab line had two flaws, fixed on this branch.** cron runs
  `/bin/sh`, which has no `pipefail`, so when `pg_dump` failed, `gzip` still
  wrote a small valid file, the pipeline succeeded, and the `&&` ran the
  prune: after a fortnight of silent failures every real copy would have been
  deleted, leaving only empty ones, and the watch, which judges by age, would
  have said all was well. And root's cron umask is 022, so the copies (the
  children's browsing history, their PIN digests) were readable by every user
  on this shared box. The line now runs under `bash -o pipefail`, with umask
  077, writes to a temporary name and renames only a dump that finished, and
  prunes only after that.
- **Roles are not in a dump**, and the section's restore steps named only
  `kids_app`. `kids_portal` needs its password again after a restore once the
  portal has been switched onto it (Part 5).
- **"The config is regenerated from the database by `genkan-adguard
  apply`"** is only partly so: the filtering rules, the clients and the
  static leases come back from `genkan-adguard`, `genkan-adguard-clients` and
  `genkan-adguard-leases`, and the admin hash and DHCP settings from the seed;
  the household's own changes in AdGuard's UI and the dynamic lease table do
  not.
- **Not mentioned:** `/var/lib/genkan` (the snapshots, the TLS key), and the
  units that live only on the box (Part 1).
- **"Nothing backs up on a schedule"** stays true for a household install; this
  box's host backups are not Genkan's and are not in the repo, so the section
  should not claim them. This plan and the hivemind page are the right places.
- The restore commands for a custom-format dump work as written (tested).

## What Tim decides

1. Whether the children's records may sit off-site, encrypted (choice 2), or
   must stay in the house (choice 4 instead), and whether the host's off-site
   leg should then leave `kids_network` out.
2. Whether to adopt the draft job (`bin/genkan-backup`, `kids-backup.*`), and
   where its copies live (choices 1, 3, 4).
3. The retention, if 14 / 8 / 12 is not it.
4. Who runs the restore drill, and when (quarterly is the suggestion).
5. The `GENKAN_BACKUP_GLOBS` line in `config.env` after the merge.
