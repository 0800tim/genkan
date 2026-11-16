# Review of two weeks of commits, 2026-10-15

What was read: every code change from 2026-10-01 to 2026-10-15. That is the
fifteen commits on master from 2026-10-03, and the six unmerged code branches
from the same day (`segment-watch`, `dinner-ends-itself`, `grant-is-for-today`,
`video-counts-both-directions`, `social-minutes-count`, `tor-counter-alerts`).
The 2026-10-15 portal and dashboard work had its own review the same day
(`research/security-review-2026-10-15.md`) and is not repeated here.

The fixes are on branch `review-2026-10-15`, cut from
`burn-2026-10-03-integration`, so merging it brings the seven 2026-10-03
branches with it.

## Fixed

**The Trends page judged every day against today's budget.** Since `genkan
grant` and `genkan unlimited` write extra minutes against one day
(`category_extra`), the analytics read today's cap and used it for the whole
window. One "unlimited today" (60 + 1440 minutes) made a 90-minute day over an
hour's budget read "Inside every budget". Each day now carries its own caps.
`test/analytics-test.sh`, 7 checks, 4 of which fail on the old code.

**The health check's "nothing has looked anything up" line had the island
subnet written in.** A household on any other `KIDS_SUBNET` would always be
told nothing had looked anything up "since never". It now reads the network off
the gateway's `kids0`, then `KIDS_SUBNET`, then the default. No suite runs the
real `genkan-health` (`release-test.sh` uses a stand-in), so this was checked by
running it, read-only, on the live box.

## Checked and sound

- **Our own DNS replies do not trip the segment watch.** A device with 8.8.8.8
  baked in is forced to our resolver, and the answer leaves `kids0` with
  8.8.8.8 as its source. That looked like a false urgent alert every ten
  minutes, in `genkan-segwatch` and `genkan ap-check` both. It is not: pcap's
  `net` matches either end, so a packet to a child never counts. A new check in
  `test/container-test.sh` (now 36) keeps it that way.
- The `</dev/null` fix for `psqll`. Every `docker exec -i` left without it is
  either not inside a loop that reads stdin, or the loop reads fd 3.
- The extension fix in `genkan-schedule`, the carrier check in `genkan-health`.
- `dinner-ends-itself`: the gateway reconciles `blocked_device_ips` every 15
  seconds and the meter refreshes AdGuard every minute, so the pause really
  does lift itself at both layers.
- `tor-counter-alerts`: nothing else reads `tor_dev`, so resetting it after
  each read loses nothing. Every value reaching SQL is checked first.
- `segment-watch`: the house-network MAC list is validated before it reaches
  SQL, and the tcpdump line is stripped of quotes and backslashes.
- Today's three branches merge cleanly onto the integration branch.

## Left for a person

1. **A dinner pause running at the moment of the upgrade will not end by
   itself.** The old `genkan dinner` wrote a parent's block onto every child.
   The new `resume` clears only the new clock. Do not deploy
   `dinner-ends-itself` in the middle of dinner, or press "on" for each child
   afterwards.
2. **The child page's suggested grant says "Raises today's cap from X"** using
   the standing budget (`kid-insights.mjs` reads `category_budgets`). If a
   grant has already been given today, X is low. Wording only.
3. **The new video counter counts download as well as upload, at the same
   250 KB a minute line.** That is the point of the branch, but a page of
   video thumbnails may now count a minute. Worth a look at the first week of
   numbers after deploying.
4. **Segment watch cannot see a device using a private Wi-Fi address.** An
   iPad gives each network its own MAC unless that is switched off, so a
   child's iPad on the house wifi will not match the MAC Genkan knows. The
   household's devices matched on 2026-09-30, so it works here today.
