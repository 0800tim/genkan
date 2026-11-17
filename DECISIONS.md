# How Genkan got here: the decision log

The reasoning behind the design, captured so the "why" isn't lost. Written
2026-08-27/28 from the conversation that built the project.

## The original ask

Tim: kids (11, 14, 16) won't get off their devices. Wants to control their
internet over WiFi, turn devices on/off, ideally by TALKING to the assistant
from his phone ("turn off Ben's internet", "kill kids wifi"). Also wants to
kill his son's Android MOBILE DATA.

## First reality checks

1. **The Genkan box is a LAN host, not the router.** The gateway is an ASUS at
   192.168.1.1 (SSH off). A host can't cleanly cut another device's traffic
   without controlling the router or ugly ARP tricks. So we needed the Genkan box to
   BE the gateway for the kids, on its own segment.
2. **Mobile data can't be touched by ANY router.** Cellular goes phone ->
   tower -> internet, never through the house. The only lever is Google
   Family Link (pause device / downtime, works over cellular). Tim already
   uses Family Link and is on Android for exactly this reason. Decision:
   Genkan owns HOME network time; Family Link owns the device + cellular;
   they run in parallel (no shared API, grant bonus in each separately).

## Hardware path (what we rejected and why)

- **Flash the Huawei HG659 with OpenWrt** -> impossible. Broadcom BCM63168,
  closed drivers, unsupported. Would brick it. Honest no.
- **OPNsense/pfSense** -> these are x86 whole-network firewalls, not router
  firmware. Overkill and the wrong shape (would route the whole house through
  a new box). Rejected for this job.
- **CHOSEN: the Genkan box as the kids' gateway** via a spare USB-ethernet adapter.
  Zero new OS, always-on, fully agent-controlled, ~$0. This is essentially
  "OPNsense-style control" but on the Linux box we already own.

## The topology we settled on

    ASUS (192.168.1.1) -> the Genkan box enp5s0 (uplink, unchanged)
                           the Genkan box kids0 (USB ASIX AX88179) = 192.168.60.1 gateway
                              -> spare switch
                                   -> son's wired PC
                                   -> TP-Link Deco X20 (AP MODE) -> kids' + guest WiFi

- USB NIC detected: ASIX AX88179 = kids0 (mac in config.env, gitignored).
- Deco X20 is APP-ONLY (no web UI / SSH / API). We don't need to control it:
  Tim flips it to Access Point mode ONCE via the app, then it's a dumb bridge
  and the Genkan box owns everything. Must NOT stay in router mode (it would NAT and
  hide devices behind one IP, defeating per-device control).
- Confirmed cabling (Tim, for his house layout): kids0 -> Deco port 1;
  Deco port 2 -> switch -> wired devices.
- DHCP: the Genkan box is the single DHCP+DNS server. Deco in AP mode runs neither.
- Guests join the SAME isolated island (internet yes; main network no).

## Security decisions

- **Segment isolation**: the kids/guest island cannot reach the main
  192.168.1.0/24 LAN where the Genkan box and all client work live. Guests get
  internet, nothing else. (nftables forward drop to RFC1918 internals.)
- **DNS forcing**: redirect all :53 to the Genkan box, block DoT (853), filter DoH,
  so a kid can't set 8.8.8.8 or "Secure DNS" to bypass filtering. (Tim asked
  what DoH/DoT were; this is why they matter.)

## Age-tiered policy (kids are 11 / 14 / 16)

One filter for all three would be wrong.
- **11 (young)**: tight. Block adult/gambling/drugs/self-harm/dating/weapons/
  VPN. SafeSearch + YouTube-restricted forced. 90 min school / 180 weekend.
- **14 (standard)**: block the harmful, keep social but logged. 120/240.
- **16 (teen)**: LIGHT TOUCH on purpose. Over-blocking a 16yo pushes them to
  mobile data or a mate's hotspot and wrecks trust. Block only the seriously
  harmful; no blanket network time cap; focus on alerts + transparency.
- **guest**: adult/malware/VPN filtering only, isolated, no per-person logging.

## What we meter, and the clever bit

Tim's real problems: YouTube/Shorts (doom-scrolling), Roblox, gaming. But he
does NOT want to time music (son sings to Spotify while studying), chess, or
talking to him. So metering is PER CATEGORY, not "internet on":
- Metered: gaming (Roblox/Fortnite/Steam/consoles) + video (YouTube/Shorts/
  TikTok/Netflix). Each with its own daily budget.
- Never metered: audio (Spotify), schoolwork, chess, messaging Dad.
- **The trick**: the Genkan box is the DNS server, so it knows which IPs belong to
  which app, and can tag encrypted traffic by category WITHOUT decrypting it
  (device resolves googlevideo.com -> those IPs = video). Per-minute byte
  counters on category IP sets tell us "actively using" vs idle.
- Honest limits (documented, not hidden): can't split Shorts from YouTube;
  YouTube Music rides on YouTube's domains (fine, Tim uses Spotify); active-
  vs-background is ~90% right; a VPN defeats categorisation (bug-bounty level).

## Modes + incentives

- **study mode**: internet on, gaming + video off, schoolwork + music on.
- **gaming off / media off**: surgical (kill Roblox while chess/Docs/Spotify
  stay up). media = video + social; audio always survives.
- **dinner / family pause**: one word pauses all kids, then resume.
- **Time budgets + bonus/earn**: daily minutes per metered category; Tim (or
  an earned chore/quiz) grants bonus; unrot-style effort->reward. Dashboard
  has +15/+30/dishes buttons.
- **Captive portal**: when blocked/out of time, the kid's screen shows a
  friendly "Time's up, earn +30 with the dishes, then see Dad" page instead
  of pages silently failing. Uses OS captive-portal detection so it pops the
  sign-in sheet on Android/iOS/Windows(wired PC)/Mac. HTTPS can't be painted
  inside an open tab (that's every cafe portal's limit too). Help lines shown
  and always reachable.

## Ethos + honesty (threaded throughout)

- Self-hosted, MIT, no telemetry, data never leaves the house. Sibling to
  Tim's `unrot` (earn screen time by learning).
- **Transparency over covert surveillance**, especially for the older two.
  Reading a teen's everything destroys trust and pushes them off-network.
  Monitor at "flag genuinely harmful", not "read their DMs".
- **Safety net**: NZ youth help lines (1737, Youthline, Kidsline) are never
  blocked, even at bedtime or during a cut. Self-harm searches -> urgent alert
  regardless of age.
- **Honest limits stated plainly**: in-app bullying (Snapchat/Insta/Discord
  DMs) is end-to-end encrypted and invisible to the network -> needs a
  consenting app tool like Bark; mobile data -> Family Link; HTTPS -> domains
  not content.

## The bug bounty (turn "they'll try to beat it" into learning)

House rule: if you find a bypass, don't quietly use it, SHOW Dad how, earn a
reward, we fix it together (responsible disclosure). Five levels, each a real
skill: DNS (lvl 1), DoH/DoT (lvl 2), static IP (3), MAC spoof (4), VPN/hotspot
(boss). Every hole found hardens the open-source project.

## Open-sourcing

- Tim wants other parents to use + collaborate (posted on Facebook, interest
  already). One-page pitch built as an artifact, working title "HEARTH" (the
  warm centre of a home; a cousin of "heart"; the opposite of everyone on
  separate screens). Naming is deliberately left open for the community.
- Repo GENERICISED: real MAC + tailnet IP removed from tracked files (they
  live only in gitignored config.env); deploy.sh generates the udev rule from
  config.env. secrets (DB password) gitignored.
- At the time: not pushed to GitHub yet, Tim holding off publicising. gh is
  authed as 0800tim. A rendered public pitch would need GitHub Pages (a raw
  .html GitHub link shows source, not the page). The repo has since been
  published at github.com/0800tim/genkan.

## Status at handover (2026-08-28, superseded)

Software built + committed, NOT deployed to live networking. Dashboard
(:8899) + captive portal (:8890) run on the tailnet. DB seeded. Waiting on
the physical build (switch + cabling + Deco to AP mode), then deploy.sh +
AdGuard Home + per-category enforcement wiring (~30-40 min). A dedicated
tmux session `kids-network` runs Claude in bypass-permissions mode in this repo.

## Hardening pass, 2026-08-29 (before the island was ever cabled)

Reviewing the firewall against its own stated guarantees turned up four things
that were written down as true but were not.

1. **The ruleset did not parse.** `set kids_block { type ipv4_addr }` needs a
   trailing semicolon, so `nft -f` rejected the whole file. Nothing had ever
   loaded it, which is why the rest went unnoticed. deploy.sh now runs
   `nft -c` first and refuses to install a file that does not parse: that
   matters because /etc/nftables.conf includes the whole drop-in directory,
   so a bad file there can stop nftables at boot and take NAT down with it.

2. **The safety net existed only in the database.** always_allow was seeded
   with 1737, Youthline and the rest, and every document promised they stayed
   reachable during a cut, but no firewall rule read the table. A blocked kid
   could not reach a help line. There is now an `@kids_allow` nft set, fed
   hourly by `genkan allow-sync` (which resolves the domains, since the
   firewall matches addresses and these sites are CDN-hosted), placed above
   the block rules in the forward chain.

3. **A blocked device fell off the network instead of seeing the portal.**
   The input chain dropped blocked devices before the DHCP and DNS accepts, so
   "off" meant no address and no name resolution: pages fail silently, which
   is the exact thing the captive portal was built to prevent. DHCP, DNS and
   the portal are now unconditional, and the accepts are pinned to the gateway
   address (without that, `tcp dport 80 accept` matched every address the Genkan box
   holds, including its main-LAN and tailnet ones).

4. **always_allow was doing two jobs.** It had grown to hold both the help
   lines and Spotify, all at scope 'global'. Loading all of it into the
   firewall allowlist would have meant the music kept playing through dinner.
   The `scope` column now splits them: 'safety' survives everything, including
   a full cut; 'category' (Spotify, Apple Music) survives study mode and
   'media off' only. New rows default to 'category', so a domain added without
   thought can never silently punch through a cut.

One rule was removed rather than fixed: `ip daddr @kids_block drop`, meant as
"and the return path". Return traffic reaches the forward chain after conntrack
has reversed the NAT, so its destination is the kid's own address, and the rule
silently killed the replies for the allowlist flows above it, taking the safety
net with it. Unsolicited inbound cannot reach the island through NAT anyway.

All of this is now held in place by `test/firewall-test.sh`, which builds a
three-namespace lab (kid, the Genkan box, internet), loads the ruleset that ships, and
asserts the guarantees with real packets. Twenty checks at the time, no
hardware needed; the suite has since grown to 31 as the Tor layer and the
static-IP defence landed.
Two of them are bug-bounty levels 1 and 2: hardcoding 8.8.8.8 still lands on
our resolver, and the known DoH endpoints are refused.

Worth knowing: writing that test caught a false pass. The isolation checks were
green only because the lab gateway had no route to the main-LAN subnet, so the
packets died on an unreachable-network error and never reached the firewall at
all. A test that passes for the wrong reason is worse than no test.

## Containerisation night, 2026-08-29

Tim: "make sure this is containerised... immune to damaging or interfering
with our local setup". The honest engineering answer: a container is only
immune if the isolation is by NAMESPACE, not by trust. A privileged
container or one with host networking could still wreck the box. So the
design is: the gateway container gets its own network namespace; the host
warden (the single remaining host-side piece) physically moves the USB NIC
into it; rules load in there with NET_ADMIN+NET_RAW and cap_drop ALL. The
interfaces that matter to the house do not exist in the container's world,
which is a stronger guarantee than any rule review.

Decisions that fell out of building it:

- **Docker over a plain systemd namespace** (Tim chose, trade-off stated):
  a Docker daemon restart takes the island down briefly; restart=always
  plus the warden re-handing the NIC covers recovery; other parents get
  the runtime they already know. The no-docker variant stays possible
  (genkan NFT_DIRECT=1).
- **The DB is desired state; the firewall is a projection.** The gateway
  reconciles kids_block from Postgres every 15s in one atomic nft
  transaction. This is what lets the portal grant earned time by writing
  a row, survives restarts and replugs, and means genkan's direct nft
  calls are just a fast path.
- **Segment guard.** Born from a real event: the Deco, freshly plugged in,
  bridged the main house LAN onto the kids' port (it was still meshed to
  the house WiFi). Starting DHCP there would have fought the house router.
  The gateway now refuses to serve until the wire is verifiably quiet, and
  fails closed if it cannot verify. First run of the guard caught its own
  silent failure: Debian tcpdump drops to a uid needing CAP_SETUID we had
  removed, died instantly, and 2>/dev/null made that look like "quiet".
  The guard now requires positive proof it listened. Twice now this
  project's lesson is: a check that passes for the wrong reason is worse
  than no check.
- **Earning back is scoped.** A quiz pass lifts only set_by='out-of-time'
  blocks. A deliberate parent block (dinner, discipline) is never undone
  by earning; that would put the kid in charge of the parent's decision.
- **Quizzes auto-credit, chores need Dad** (Tim chose): instant feedback
  for learning, human judgement for claimed housework. Both land in the
  same time_events audit trail.
- **Deco field notes**: X20 is app-only, no web UI, no API, no rooting
  path. Factory reset + standalone network + Access Point mode is the
  entire setup. "Nero" is a fine SSID.

## The bigger picture (Tim, same night)

Omarchy thin clients as the reference distribution: any PC with two NICs,
install Omarchy (agent-first OS, Docker preinstalled), clone this repo,
tell your agent to follow the runbooks. Learn-to-earn grows into a full
curriculum system (NZ first, runbooks so any country's parents can have
their agent generate banks), per-kid AI tutors that adapt and encourage,
and the repo stays 100% kids' wellbeing and education: no commercial
content in it, ever. Naming shortlist researched (research/naming.md);
Porchlight currently leads; decision deferred to Tim/community.

## Repo shape: monorepo for now (2026-08-29)

Tim asked: one big monorepo, or several libraries/repos? Decision: ONE
repo until it hurts. Reasons: the parent's setup story is "clone one
thing, tell your agent to read CLAUDE.md"; agents navigate a monorepo
better than a constellation; the pieces (gateway, portal, quizzes, docs,
future voice container) version together while the interfaces are still
moving. Revisit when there are real external consumers of a piece: the
quiz-bank format and the voice container are the likeliest first
extractions (npm package / separate image). The commercial folder is
already a separate private repo and stays one.

## Security review + hardening, and Omarchy direction (2026-08-29, late)

An independent adversarial review (research/security-review-2026-08-29.md)
confirmed the containment is genuine: nothing in the island can reach the
house LAN, tailnet or Postgres, the containers are unprivileged with
cap_drop ALL, and the SQL is parameterised. It found one real HIGH: the
island forward chain defaulted to accept, so a static IP outside a device's
reservation escaped every control. Closed with a kids_known default-deny set
(reservations + active leases, reconciled from the DB), proven by tests. Also
closed: the portal ?kid= identity switch, AdGuard holding NET_ADMIN in the
shared namespace, IPv6 falling through the v4-only rules, and the earn/argv
low findings. A committed dev credential was replaced with a placeholder and
deploy now generates a real one; docs/GO-PUBLIC-CHECKLIST.md tracks the
history scrub still needed before any public push.

Direction set by Tim tonight: Omarchy-first. Studied the Omarchy repo and
built install/omarchy-setup.sh + the runbook. The through-line of every idea
dump (logged verbatim in memory) is LOCAL and THEIRS: family protection that
lives inside their walls, not the cloud, no surveillance, bring your own AI.
That is the emotional spine and every piece of copy must protect it. Bigger
vision now spans voice ("Hey Claudia" with speaker ID and a phone-notify
audit trail, impersonation as a bug-bounty Easter egg), home automation (Home
Assistant), a full learn-to-earn curriculum, and per-kid AI tutors. DHH
endorsement is a stated goal; trademark use stays strictly nominative. Monorepo
for now (revisit when a piece has real external consumers). Commercial thinking
stays entirely in the separate private repo.

## Public, and the documentation audit (2026-08-29)

The repo is now public at github.com/0800tim/genkan. Everything above about
"not pushed yet" is history; docs/GO-PUBLIC-CHECKLIST.md carries what that
means for the items on it, including the history scrub.

A full documentation pass ran the same day, checking every document against
what the code actually does. Four things worth recording, because they are the
same failure mode each time: **a document that describes an intention in the
present tense is indistinguishable from a document that describes behaviour,
and only one of them is true.**

1. **Shipped features were undocumented.** Per-service byte accounting
   (genkan-servicemap, genkan-servicemeter, schema-services.sql) and device
   classification (genkan-classify, schema-devices.sql) both existed, were
   tested, and appeared in no prose anywhere. The second one is a genuine
   selling point: your smart lock is never cut when you pause the kids,
   because the group commands only touch devices classed `personal`.
2. **The tool count drifted.** Documents said nine shell scripts; there are
   fourteen. deploy.sh installs thirteen of them.
3. **The Tor layer read as a design.** docs/tor-and-safety.md still carried a
   "wiring checklist for the main agent" for work that had shipped, while the
   one piece that had NOT shipped, the alert pass that turns a `tor_dev`
   counter into an alert row, was buried in the same list. Corrected: the IP
   road blocks and counts, but only the DNS road tells a parent. Named
   plainly, because a half-built tripwire you believe in is worse than none.
4. **The database story had a hole.** docs/DATABASE.md listed six of the ten
   schema files, in an order that would have silently produced a
   `device_roster` view with no device class, and claimed compose provisions
   Postgres. It does not: compose joins an external `postgres` network and
   expects a container to be there. There is also no seed for the `tasks`
   table, so a fresh install has no earnable chores at all.

Two new documents came out of it: docs/CLI.md (every command, its arguments and
what it really does, written from the scripts) and docs/OPERATIONS.md (health
checks, what each timer does, reading the logs, what the segment guard refusing
to start means, a device with no internet, rotating the AdGuard password,
backup and restore).

Open, and deliberately not fixed in a documentation pass:

- **python3 is missing from the gateway image.** The Dockerfile installs
  nftables, iproute2, ping, tcpdump, psql and ca-certificates. The entrypoint's
  `reconcile_set` uses python3 to read the current nft set, so the comparison
  always sees an empty set and rewrites both sets every fifteen seconds. The
  island works because the rewrite is idempotent, but the "has anything
  changed" check does nothing, the logs are noise, and `adguard_lease_ips`
  (the optimisation that gets a freshly joined device online without waiting a
  minute) silently returns nothing.
- **No systemd unit for the dashboard ships in the repo.** It exists only on the
  reference box. OPERATIONS.md now carries a minimal one to copy.
- **No seed for `tasks`.** DATABASE.md carries the INSERT to run.
- **`schedules` is a table nothing reads.** Bedtimes are not automatic yet.

## Two live-view bugs, and what they exposed (2026-08-29)

Tim, looking at the live page: *"the chart at the top seems to be just showing
video for everything... If I was downloading a game update, that should just be
other"*, and *"the 'who's using it right now' keeps flashing in and out"*.

**The chart.** Three separate faults, stacked.

1. **The domain map was never in the repo.** `category_domains` is the whole
   basis of per-category metering, and the forty-odd rows on the reference box
   had been typed in by hand and never committed. A fresh install had an empty
   map, so nothing could ever be categorised. It is now seeded in
   `config/db/schema-categories.sql`, with the CDN names that actually move the
   bytes rather than only the front doors: nobody streams from netflix.com,
   they stream from nflxvideo.net.
2. **Shared front doors were metered.** `genkan-catmap` tagged any address that
   answered for a category domain. A bare `googlevideo.com` lookup returns a
   general Google edge address that also serves search, Gmail and the Play
   Store, so every byte a phone sent to Google was counted as video. That is
   precisely what Tim was seeing. The mapper now tags an address only if it
   answered for exactly one category and for no uncategorised name in the
   window it scanned, and withdraws one that turns out to be shared. It also
   ignores `0.0.0.0`, which is what a blocked query resolves to: without that,
   one blocked domain could tag the null address and swallow the island.
   The cost is honest and stated in METERING.md: a dedicated CDN host that
   appears once beside an uncategorised name is dropped too, so a category can
   read low. Under the true figure is a far smaller lie than colouring the
   whole house with it.
3. **The address sets were add-only.** `genkan-catmeter` added to `gaming_ips`
   and `video_ips` and never removed, so a mis-tagged address kept colouring
   traffic until the container was restarted. It now reconciles: flush and
   refill in one transaction, the same pattern the gateway's `reconcile_set`
   already uses.

**Downloads are not screen time.** A 60 GB console update is the biggest thing
on the wire all evening and it is not playing. `download` is now a category of
its own with its own nftables set, its own band on the chart and its own
colour, and it is deliberately excluded from budget enforcement. Two rules
separate it from play: the content-delivery names are longer domain suffixes
than the gaming names they sit under (so `cs.steampowered.com` beats
`steampowered.com`), and more than 50 MB in one minute to a *gaming* address is
booked as a download regardless. The rate rule is not applied to video, where
4K streaming is legitimately fast. The same threshold is used by the live chart
and by the meter, so what a parent sees and what gets booked agree.

`config/nftables/kids.nft` is baked into the gateway image, so the new sets only
reach a running island on a rebuild. `genkan-catmeter` therefore creates them
itself when they are absent, once, the same way `genkan-servicemeter` creates
its own chain. An island upgrades on the next minute tick instead of needing
the container restarted.

**The flicker.** The "who is using it right now" list was rebuilt from scratch
whenever its membership *or its ordering* changed, and a device only appeared
at all if it had moved a byte in that 1.5-second tick. A video buffering or a
game between rounds dropped a device out of the list and put it back a second
later, and two devices swapping places tore the whole card down. Now anything
that has moved a byte in the last five minutes stays listed, fading as it goes
quiet and showing its live rate (which may be zero) rather than a stale one,
and rank changes move the existing rows instead of rebuilding them. Five
minutes matches the roster's own "online" window, so a device leaves the list
at about the moment it stops counting as online.

## The speed test belongs inside the dashboard (2026-08-29)

The Speed link pointed at the gateway's own address on the family network, port
8877. The test has to run there, because the gateway is the only machine that
can see the family's wifi from the inside. But a parent reading the dashboard is
on the other side of the gateway, on the admin network, so the link was dead for
exactly the person it was for.

Two ways to fix that: publish the speed test on the admin side as well, or proxy
it through the dashboard. We proxied it, at `/speed`. The dashboard already sits
on both sides of the gateway and is already the one private front door a parent
uses, so proxying adds no new listener and nothing new to secure. Publishing a second
port would mean a second address to remember, on a page whose whole job is to be
the one place a parent looks. The measurement endpoints stream through
untouched, because they move tens of megabytes and buffering them in order to
rewrite them would defeat both the measurement and the memory budget. The
gateway's address is asked of docker rather than hardcoded, since it changes
whenever the container is recreated, and it is looked up again on any connection
failure, which is exactly the moment it has moved.

Then two bugs, which together produced a confidently wrong number. That is worse
than an obvious zero, because nobody goes looking for it.

1. **The prefix was bypassed.** The page's own script asked for `/ping`,
   `/download` and `/upload` as absolute paths. Right when the test is served at
   its own root, wrong the moment it is proxied under `/speed`: every one of
   those requests landed on the dashboard instead. The proxy now points them at
   the prefix, naming the five endpoints explicitly rather than rewriting by
   pattern, because a pattern eventually rewrites something that was not a
   request.
2. **A failed request counted as throughput.** The client booked 8 MB whenever
   an upload fetch *resolved*, success or not. A 404 answered in nine
   milliseconds was therefore recorded as 8 MB transferred, which scores at
   roughly 7 Gbps per stream. That is how a wifi link reported 2.2 Gbps beside a
   download of exactly zero: nothing was moving in either direction, and only
   one of the two numbers looked obviously wrong. Uploads now count what the
   server confirms it received, which is what the comment above them always
   claimed. A non-2xx download or ping is an error rather than a slow link, and
   a phase where every stream failed raises instead of returning a figure
   computed from an elapsed time and no bytes.

The bar also names the leg it measured. Through the dashboard that is this
device to the box over whatever network you are on, which is not the family
wifi, and the page should not let anybody assume otherwise.

## A System page, on its own slow clock (2026-08-29)

Genkan runs on a box, and the box is the single point of failure for the whole
family's internet. There was nowhere to see whether it was full, hot or
thrashing. `/system` shows CPU, memory, disk, load, uptime, the Genkan
containers and temperature as tiles, then processor, memory and network over
time, with download and upload as separate lines.

Everything is read straight from `/proc`, `/sys` and `statfs`. Nothing shells
out to `top`, `df` or `free` on a timer, because a family gateway can be a
Raspberry Pi and a page that costs a process spawn every few seconds makes the
thing it is measuring slower. One sample is about six small file reads.

**Its own SSE stream, not the live wire.** The live wire samples the family
network every 1.5 seconds through a `docker exec`, and it deliberately only runs
while somebody has Right Now open, because each tick costs a container round
trip. Box health wants the opposite: a slow sample, every ten seconds, that
never stops, held in a three-hour ring buffer in memory. Then the charts have
history the moment the page opens rather than starting from a blank plot.
Bolting it onto the live wire would have meant either making the household
stream carry numbers no other page uses, or tying the box's history to whether
anyone happened to be watching traffic. So: its own sampler, its own buffer, its
own `/api/system/stream`. Nothing is written to the database.

The page answers before Postgres is consulted, so it still renders when the
database is the thing that is broken, which is exactly when a parent goes
looking at it.

Two deliberate absences. Every metric degrades to "n/a" with a reason rather
than to zero, because a health page that invents a zero is worse than one that
admits it cannot see. And the private address the dashboard is reached over is
not listed among the network cards, because this is the page that gets
screenshotted.

## Two public demos, running the real code (2026-08-29)

A stranger arriving at the repo could read about Genkan but not see it. Both
halves are now live: `demo.genkan.nz` is the parent's dashboard and
`quiz-demo.genkan.nz` is the child's captive portal with playable
quizzes.

**The real code, read only, not a copy.** `demo/compose.yaml` bind-mounts
`../dashboard` read only and runs `node server.mjs` and `node portal.mjs`, the
same files the household runs. A demo built as a separate copy is a demo that
drifts, and a drifted demo is a lie with a URL. Mounting the real thing means
improving the dashboard improves the demo on the next restart, and it means the
demo exercises the same code paths a household does, including the control API
and its token cookie. The cost is that the demo has to be made inert by
construction rather than by being a different program, which is a higher bar and
worth meeting explicitly:

- Its own Postgres, its own volume, its own docker network. No route to the
  shared `postgres` container and no credentials for it.
- No docker socket mounted. `docker exec` is the only way anything in a
  container could reach `nft` or `hearth-gw`, so that path does not exist
  whatever the code does.
- `HEARTH_DEMO=1` replaces `runKidnet` and `runTool` in `server.mjs` with
  functions that return "This is the demo, so nothing was actually changed", so
  no path reaches `execFile`, and switches the live sampler to a synthetic one.
- `bin/` is not mounted, so there would be no `genkan` to run.
- No `NET_ADMIN`, no host networking, no privileged flag.

With the flag unset, which is every household install, all of that is a strict
no-op: the guards are ternaries that evaluate to exactly the code that was there
before.

**The earn guard is relaxed only under the flag.** The portal's `?kid=` override
lets a parent see what a child sees, and at home it is deliberately view only: a
POST needs the request to come from that child's own device, because earning
from somebody else's device would let one child farm another's minutes. The
public demo has no real devices at all, so under that rule the quizzes could be
read and never played, and a portal you cannot play is not a demo of anything.
`HEARTH_DEMO` lifts the device match, and only that. The household's own portal
is untouched, and the demo's database is invented and reseeded nightly, so there
is nothing there to farm.

**It says it is a demo.** A stranger landing on the portal saw a child's name
and a real-looking clock with nothing to mark it as invented, and a screenshot
of that would have travelled as the real thing. Every portal page now carries a
banner. Nothing renders at home.

One demo child is deliberately out of time, in the seed, so the nightly reseed
keeps it that way. A demo where everybody has minutes left never shows the
screen worth showing.

## The tests were passing without testing (2026-08-29)

`chk_not` reports PASS when its command fails. That is right for "the firewall
refused the connection" and catastrophically wrong for "the probe binary was not
installed". A missing binary exits 127, so on any machine without netcat these
assertions went green having checked nothing:

    kid cannot reach the main house LAN
    kid cannot reach the host postgres network
    kid cannot reach the tailnet
    kid cannot use DoH
    a static-IP squatter gets no internet
    a blocked kid loses the internet
    the vacuum cannot reach the rest of the internet
    a phone cannot reach the main house LAN
    a cut-off phone loses the internet
    a cut-off phone cannot use the camera grant as a way around it
    an unknown device gets no internet even under IoT policy

Eleven assertions across `container-test.sh` and `iot-policy-test.sh`, and they
are the guarantees the whole project rests on. Worse, the positive assertions
using the same probe failed at the same time, so a run read as "a few failures
on this distro" rather than "the harness is not executing", which is the most
misleading presentation available.

This was not hypothetical. A default Arch install has no netcat, and Arch is the
intended production gateway platform. The first parent to run these suites on a
minimal distro would have been told their children were isolated when nothing
had been checked.

Three changes, chosen to fix the class rather than the instance:

1. `chk_not` treats exit 127 as a hard failure and says the probe did not run.
2. **Every probe moved off netcat onto bash's own `/dev/tcp`.** Bash is already
   running the suite, so there is no external binary left to be missing. That is
   the actual fix: a guard against a missing tool only helps for the tools
   somebody thought to guard.
3. All seven suites fail loudly on a missing tool up front, and `nft` is
   discovered with `command -v` rather than hardcoded to `/usr/sbin/nft`. Debian
   and Ubuntu put it in `/usr/sbin`, Arch puts it in `/usr/bin` and keeps
   `/usr/sbin` only as a compatibility symlink. A distro without that symlink
   would have failed these suites in a way that reads as a firewall bug rather
   than a missing binary, which is the worst thing to hand somebody validating a
   new platform.

`adguard-test.sh` was audited and left alone: it uses curl, but every assertion
is a positive match against an expected value, so a broken probe fails rather
than passes.

The IoT half of this was found by a second agent auditing all seven suites after
the first two had been fixed. The lesson recorded here is that "I fixed the ones
I was looking at" is not a finished job when the defect is a pattern.

## The IoT policy was protecting nothing (2026-08-29)

`genkan-iot-policy learn` resolved the vendor addresses correctly and then threw
them away. Several of a vendor's domains routinely resolve to the same CDN
address, and Postgres refuses an `ON CONFLICT DO UPDATE` that touches one row
twice in a single command. The error went to `/dev/null`, so the tool logged
"resolved 28 addresses" while storing none.

Every vendor-restricted device therefore had an empty allow list, and an empty
allow list is read by the firewall as no restriction at all. That fail-open is
deliberate and still right: "we have not learned the addresses yet" must never
mean "block the front door lock". But it means the camera lockdown this project
advertises had never actually been in force. `SELECT DISTINCT` fixes the write,
and the write no longer hides its own failures: a storage failure now logs the
Postgres error and raises an urgent alert.

Two related honesty fixes came with it:

- **The alert never cleared.** "Policy failed to validate, the previous rules
  are still in force" sat on the dashboard long after a later run succeeded. A
  banner that is no longer true is worse than no banner, because it teaches a
  parent to ignore the red ones. A good run now retires the failed runs before
  it, and the alert carries the nft error instead of dropping it.
- **A device on a lead that is not attached now says so.** A device set to
  vendor-only whose brand Genkan cannot identify is not restricted at all. That
  was a note in a terminal nobody reads. It is now a dashboard warning that
  names the device and prints the command that fixes it.

The general rule this is filed under: **a security control that silently does
nothing is worse than one that is switched off**, because the household believes
it is protected. Anything in this project that fails open must say so where a
parent will see it.

## Presence, ownership, and a cookie that switched itself on (2026-08-29)

Five fixes to the Devices page and the controls, grouped because they share a
cause: the page was confidently reporting things it did not know.

**Online was reading the lease, not the wire.** `last_seen` is refreshed from
the DHCP lease list, and a lease outlives the device that holds it by up to its
full duration, so a phone that left the house in the morning showed a green dot
all day. Presence now comes from the gateway's neighbour table, which only knows
about kit that has answered ARP recently, and is stored separately in
`present_at` (`config/db/schema-presence.sql`). "Seen before" and "here now" are
different questions and now have different columns.

**A duplicate lease crashed the scan.** One device can hold more than one lease,
a renewal on a new address or a static plus a dynamic entry, and Postgres cannot
apply `ON CONFLICT` to the same row twice in one statement. `DISTINCT ON` keeps
the newest row per MAC and per address. The same defect as the IoT one above,
found in a different tool on the same day, which is why both are written up
rather than quietly patched.

**The classifier was overwriting the parent.** An SMS gateway filed by hand as
an appliance reverted to a personal device on the next sweep. The guesser now
only touches devices nobody has ruled on: unknown kind, still on the default
class, no owner and no label. A guess must never beat a decision.

**The `dash` cookie was spelled `HttpOnly=false`.** Browsers key off the
attribute name alone, so writing it at all switched HttpOnly on. The page's own
script could then not read the token, every control POSTed to a 403, and the
client reloaded 600ms later straight over the error message. Gaming, media,
dinner, assignment: none of it worked, and none of it said so. The cookie is
fixed, and no control call reloads over a failure any more. The lesson kept: a
control that fails must never be allowed to erase the evidence that it failed.

**Phones with a randomised address are named.** Both iOS and Android rotate
their wifi MAC, and when they do the phone arrives as a new unnamed device and
quietly loses its owner, its tier and its metering. Two of three children were
uncovered this way and nothing had said so. The Devices page now flags those
phones and explains how to turn the rotation off for this network.

## The publish scanner had to stop crying wolf (2026-08-29)

`tools/publish.sh` checks the repo for things that must not go public. It was
failing on four things that are all fine: the author's name in `LICENSE` and the
design notes, the `guest-adult` and `guest-kid` role labels (rows in `children`,
but not anybody), and the MAC-shaped test fixtures. Its own comment warns that a
scanner which cries wolf is one people learn to ignore, and it was well on the
way to being exactly that.

Quietened on those four, it immediately found what it is actually for: example
parent names left in the voice documentation. Genericised.

The author's name is now pinned in the script rather than read from git's
`user.name`, which on this machine is an agency account. It is allowed in
`LICENSE` and `DECISIONS.md` and is a hard failure anywhere else, so a future
README rewrite cannot reintroduce it as an example.

Every child's name anywhere in this repo is invented. Most documents use Ada,
Ben and Cleo, `docs/HOUSEHOLD-ROLES.md` uses Robin, Toby and Elsie, and the
public demo's household is Piper, Rangi and Nova. The real names live only in
the database on the family's own box, and never in a tracked file.

## The parent could not make content, only switch it on (2026-08-30)

The Learn to earn screen let a parent decide who a bank was offered to and what
a pass paid them. It did not let them write one. Every quiz in the house came
from an agent editing JSON in `portal/quizzes`, which is fine for the person
who built this and useless for a parent on the couch. Three things followed
from that gap.

**Banks a parent writes live in the database, not the repo.** `portal/quizzes`
is tracked in git. A family's own bank sitting in there is one `git pull` away
from being deleted, and a spelling list for one child is not something to open
a pull request about. So `quiz_banks` and `quiz_bank_questions`
(`config/db/schema-quizbanks.sql`) hold them, and the portal merges the two
shelves at load: files first, then the database, a file winning a clash of ids.
The dashboard refuses to create an id a file already owns, so a clash means
somebody installed a file over the top, and installing a file is the more
deliberate act of the two.

**One rule bends, and it is the size rule.** A file bank needs four rounds'
worth of questions before the validator will pass it. A database bank goes live
once it holds one full round. A parent who has written twelve good questions
should not be told to write twenty-eight more before their child sees any of
them. The bank's card says "live, but small" and shows how far off four rounds
it is. Nothing else differs: same server-side grading, same difficulty ramp,
same cooldown, same cap.

**The earn numbers stopped being constants.** The cooldown, the daily cap, the
perfect-round bonus and the fallback price of a pass were four numbers in
`portal.mjs` that only an editor could change. They are now `earn_settings`,
one household row and an optional row per child, resolved by
`earn_settings_effective`, with the old constants as the last fallback. A
household that never opens the screen behaves exactly as it did. Each one is
explained in plain language on the screen itself, because a number with no
explanation gets set to something silly once and then never touched again.

**Performance is shown per question, not just per bank.** `quiz_rounds` and
`quiz_answers` already recorded every graded round including the failures, and
nothing read them back to the parent. A bank now shows its pass rate, its
average score, the questions nearly always got wrong and the ones nearly always
got right. A bank nobody passes writes no `time_events` row at all, so the
failures were the half of the picture that was invisible. The prompt text now
goes to the browser so those lists mean something; the choices and the answer
index still never leave the server.

**The AI half is a runbook and a briefing command, not a service.**
`bin/genkan-quiz-suggest` gathers what one child passes, avoids, gets wrong and
has been looking up, and prints it with a prompt on the end.
`docs/runbooks/quiz-suggestions.md` is the recipe. The script calls no AI and
Genkan ships no scheduler for it: the recurrence and the model call are the
parent's own agent, and the briefing leaves the house only when a human pastes
it. That is the boundary, and it is a design position rather than a missing
feature.

Still not built, and said plainly in the runbook: nothing runs on a schedule,
nothing measures whether a suggestion worked, and a whole bank written as JSON
cannot be pasted into the dashboard. It goes in as a file through
`genkan-quiz install`, or it is typed a question at a time.

## Learn to earn was a memory test (2026-08-30)

A child out of time could reach the portal and the quizzes and nothing else. So
the only questions they could answer were ones they already knew the answer to.
The feature's whole claim is that effort earns time, and it was paying for
recall, which is a stock of knowledge a child already had rather than anything
they did that afternoon.

**A reading list that survives a total cut.** `scope='learn'` rows in
`always_allow`, resolved into the same `@kids_allow` nft set as the safety net,
because the firewall matches addresses and does not care why. Around forty
sites, seeded by `config/db/schema-learn.sql` and `schema-learn-intl.sql`.

**Two scopes, not one.** `safety` and `learn` sit in separate scopes even though
they land in the same firewall set, because the two promises are different and a
parent must be able to reason about them separately. Safety is the youth help
lines and it must never be narrowed. Learn is a reading list and it is a
household's to choose. Merging them would mean a parent trimming the reading
list could quietly trim 1737.

**The list rejects video sites, and that is the rule people argue with.** Five
tests: no social feed or messaging, not video-first, not aggressively monetised
at children, no account needed to read, and no route to general web content. The
second one did the most work. BBC Bitesize, ABC Education and PBS LearningMedia
all describe themselves, in their own marketing, as video libraries first. They
are good sites. They are also, to a child who has just been cut off for spending
too long watching things, a way back to watching things with a school's logo on
it. A list that lets in one video site has no principle left to refuse the next.
The same test rules out anything that is really a search engine wearing a
library's name, Trove included, because a search box is a route to the whole web.

**Deliberately dull, and deliberately short.** A short list that actually passes
those tests is worth more than a long one that quietly fails a couple. Every
rejection in `docs/READING-LIST.md` is a real one: a site that looked like an
obvious yes until it was checked.

The honest gap this opened: Genkan still cannot see that a child spent forty
minutes reading before the round, so it pays them exactly the same as a child
who guessed well. The signal exists (`dns_log`, and now `quiz_study_visits`) and
nothing prices it. `LEARN-TO-EARN.md` keeps that open.

## A curriculum, not a demo (2026-08-30)

Eight quiz banks was enough to prove the mechanism and not enough for a real
child to live on. A ten year old exhausts the interesting half of eight banks in
a fortnight, and then learn-to-earn is a chore with a cooldown on it.

Over 40 banks now, more than 2,000 questions, NZ Years 1 to 3 through NCEA
across every learning area including Aotearoa New Zealand histories, te reo
Māori, the arts and health and PE, plus the UK, the US, Australia, Canada and
Ireland and a set of general-interest banks. Three rules held while writing
them.

**Every question carries an explanation.** Not a right-or-wrong tick: a sentence
written for the child who got it wrong. This is the single most load-bearing
rule in the format, because the explanation is the study material. A bank
without them is a test, and a test does not teach anybody anything.

**Every question carries a difficulty, including the original eight.** The ramp
shipped before the banks did, and the eight banks written before it had no
`difficulty` fields, so they were sampled flat while every new bank ramped. Two
classes of bank behaving differently is the kind of inconsistency nobody
remembers six months later, so the eight were backfilled rather than left as a
documented exception.

**A study page per bank.** `/study/<bank>` in the portal lists every question,
its answer and its explanation. No cooldown, no cap and no round token, because
reading earns nothing and there is therefore nothing to farm. It is the answer
to "I got three out of ten and I do not know why".

What this is not, said plainly here and in the README: a validated curriculum.
Nobody has marked it against a syllabus document. Coverage is broad but uneven
because it grew out of what real children in one house were actually studying:
maths has a bank per year band and te reo Māori has one beginners bank. It is a
large, carefully
fact-checked set of questions meant to sit alongside school rather than replace
any of it. Claiming more than that would be the easiest lie in the project to
tell and the fastest one to be caught in by a teacher.

## Badges, and why the house board is not a leaderboard (2026-08-30)

The ask was blunt: badges, and get the siblings battling each other on an
achievement board. Badges got built. The battle did not.

**A raw leaderboard punishes the youngest by construction.** Rank children on
total minutes earned or total rounds passed and the seven year old loses to the
fifteen year old every single day, forever, and no amount of effort changes it.
A feature meant to make learning feel good would be a daily reminder of a race
they were entered into and cannot win. Public failure motivates the child who is
already winning.

**The mechanics that were refused, and why.** A streak that breaks is a
punishment dressed as a reward, and "don't break the chain" is a tool of the
attention economy this project exists to push back against: importing it into
the one part of Genkan that is meant to feel unlike a phone would be copying the
enemy's toolkit. A handicap multiplier for the younger child is still a formula
standing between a child and an honest answer to "how am I doing", and a clever
kid will treat it as a puzzle while a parent has to defend it.

**So badges are personal.** Every one is a milestone against a child's own
history: first pass, first perfect round, ten passes, a bank mastered, tried
something new. Awarded with `ON CONFLICT DO NOTHING` on a unique index, so a
retried request can never hand out a second row to gloat over.

**And the one comparison that ships is chosen so age does not win it.** The
house board deals only in improvement lately, how many different banks somebody
has tried, how often they came back after a flop, and how much they read up.
Every one of those is available to a seven year old on the same terms as a
fifteen year old.

**It is off by default** (`board_settings.enabled`). A household should not pull
an update and find a new social feature between their children. A child's own
badges and their own earnings are always visible to that child, whatever the
switch says. Full reasoning in `docs/GAMIFICATION.md`.

## A device nobody has claimed should not get the whole internet (2026-08-30)

The island was default-deny by source address, and a DHCP lease was what got you
into `@kids_known`. Which meant a lease was the whole identity check: plug in a
new phone, get a lease, get unfiltered internet, because no child owned it and
so no child's rules applied. Every control in Genkan hangs off "whose device is
this", and the answer was "whoever asked for an address".

**Claiming, not logging in.** A login needs a credential per child, which means
a password a child can share, forget, or find written down. Instead an
unrecognised device is restricted until somebody says whose it is, and the
device is told so on a page rather than left looking broken.

**A child's claim grants nothing on its own.** This is the decision that matters.
A self-claim marks the device `claim_pending` and it **stays** in the restricted
lane until a parent confirms it. An earlier draft let a pending device run at
the house's tightest filter level instead, on the reasoning that some access is
better than none. That does not work, because a time budget belongs to a child
and not to a device: a younger child claiming the eldest's name would inherit
her clock, and in this household the eldest has no daily limit at all. Unlimited
time was exactly the prize worth lying for. With confirmation required, lying at
the claim page gains a child precisely nothing, so there is no reason to try it
and no arms race to run.

**Below the safety net, never below it in importance.** The `kids_unclaimed`
drop rule sits underneath `@kids_allow` in the ruleset, so an unclaimed device
still reaches the help lines and the reading list, and its port 80 is redirected
to the portal. A device nobody has named is still a person, and possibly a
person in trouble.

**Off by default**, with an observe mode. `claim_settings.mode` ships as `off`,
so a household that pulls this update sees no change at all. Observe restricts
nothing and reports what enforcing would catch, because on a house that has been
running a while that number is always higher than expected. The same call
`schema-badges.sql` made, for the same reason.

## Attacking our own box, and four things it found (2026-08-30)

A security review and an adversarial pen test of the surface, filed as
`research/security-review-2026-08-30.md` and `research/pentest-2026-08-30.md`.
Four findings, and each one changed a rule rather than just a line.

**SQL injection reachable from the dashboard API.** `genkan recent` and `genkan
topsites` interpolated their row limit straight into SQL. Both are on the
dashboard's HTTP allowlist, and `psql -c` will happily run a second statement,
as the Postgres superuser. Proven end to end before it was fixed. Every argument
now goes through one of the gates, and the rule written next to them is that a
limit is not exempt: it was the argument that was obviously a number that nobody
thought to gate. The command-line-only sites (`assign`, `infra`, the audit
trail, the minutes and reasons, the ids read back out of the database) were left
for a second pass; that pass is the next entry.

**One DNS lookup could switch off every safety alert.** A DNS label may
legitimately contain a dot, and AdGuard stores that as a literal backslash-dot.
`genkan-dnslog` fed the stored name into `COPY ... FORMAT text`, whose backslash
grammar aborts on it. The transaction rolled back, and because the next run keys
off `max(ts)` in `dns_log`, the same poison was fetched and failed again, for
good. `genkan-alerts` reads `dns_log`, so while that was stalled no Tor,
darknet, drugs, VPN or self-harm alert could fire and nothing on the dashboard
said so. It also gave per-lookup evasion: send one poison query and the batch
carrying the lookup you did not want seen goes with it. One `dig` from a laptop
was the whole attack. CSV has no backslash grammar, so that is what it uses now,
and a failed ingest raises an urgent alert and exits non-zero. **The silence was
the real damage, not the parse error.**

**The portal's `?kid=` override trusted the URL.** It was meant as a parent's
preview from the dashboard. Any device on the island could name any child and
read their minutes, tasks and history. No writes, but a sibling on a new phone
could see exactly how much time you had left, which is precisely the sort of
thing siblings do. It now needs `PORTAL_PREVIEW_TOKEN`, which only the dashboard
holds and which is absent from the household's own portal container, so a device
on the island cannot use the override at all.

**The publish scanner printed a clean board when its checks had not run.** Two
checks, real children's names and author placement, printed nothing when the
database did not answer or `HEARTH_AUTHOR` was unset. Not a warning: nothing.
The two most valuable checks in the file were the two that failed open. They now
report a check that could not run as a leak, because that is the safe reading.
It was also blind to binaries, since `grep -I` skips them, and a screenshot of
the dashboard is the single most likely way a child's name, a MAC and a private
address leave a house at once. Binaries are refused outright rather than
scanned.

The pattern in three of the four is the same one the test suites taught us on
2026-08-29: **a check that cannot run must fail loudly, never quietly.** Silence
reads as success to everybody who looks at it.

## A bad git command destroyed uncommitted work (2026-08-30)

`git checkout dashboard/portal.mjs` discarded an agent's uncommitted work and
there was nothing to recover from. Good intentions and a careful rule about
which git commands to run are not a safeguard, because the whole failure mode is
somebody running the command anyway.

`tools/worktree-snapshot.sh save` commits the entire working tree, tracked and
untracked, to `refs/hearth/snapshots` every couple of minutes. Three properties
make it safe to leave running:

- **A separate ref.** It never appears in branch history and is never pushed, so
  it cannot pollute a commit or a pull request.
- **Its own index file.** It never disturbs what is staged for a real commit. A
  safeguard that surprises the person it is protecting gets turned off.
- **Ordinary git underneath.** Recovery is `git show <ref>:<path>`, readable by
  any git tool. A bespoke backup format would be one more thing to be broken at
  exactly the moment it is needed.

It skips the commit when nothing has changed, and git deduplicates blobs, so
snapshotting an unchanged tree costs almost nothing.

**The script is in the repo, the timer is not.** How often a box snapshots, or
whether it does at all, is not a household concern, and a family running Genkan
does not need this at all. It is a development safeguard and `docs/CLI.md` says
so.

## Bedtimes ran themselves, and set_by decided who may lift what (2026-08-30)

An outside reviewer called scheduled bedtimes the largest functional omission,
and they were right. The `schedules` table had been in `schema.sql` since the
first night and nothing read it. Every bedtime in this house was a parent
typing `genkan off kids` at nine and remembering to type `genkan on kids` at
seven. The remembering is the part that failed. **A child who wakes to a dead
network because nothing lifted it has been punished by an oversight**, so the
morning restore is the half that matters, not the bedtime.

`bin/genkan-schedule` runs every minute. What is new is not the timer, it is
the precedence rules, because that is the part somebody will get wrong later.

### The precedence table

`category_state.set_by` already said who put a block there. It now decides who
may take it away.

| `set_by` | who set it | who may lift it |
|---|---|---|
| `agent` | a parent, by hand or on the dashboard | a parent |
| `out-of-time` | `genkan-meter`, at zero minutes | earning, and a parent |
| `over-budget` | `genkan-catmeter`, a category over its cap | `genkan grant`, and a parent |
| `bedtime` | `genkan-schedule` | `genkan-schedule`, and a parent |
| `earned-back` | the portal or `genkan reopen` | not a block |
| `schedule-lifted` | `genkan-schedule`, in the morning | not a block |
| `new-day` | `genkan-meter` and `genkan-catmeter`, when the new day's minutes arrive (added to this table 2026-10-21) | not a block |
| `granted` | `genkan grant` and `genkan unlimited`, lifting an over-budget block (added 2026-10-21) | not a block |

Five rules fall out of it, and each one is a real failure that was possible
before it:

**A schedule never lifts a block it did not apply.** The morning lift is
`UPDATE ... WHERE blocked AND set_by='bedtime'`. If Dad said no gaming today,
the sun coming up does not undo it.

**A parent always beats a schedule, and the override lasts until the next
boundary.** Turning the internet back on at half past ten writes
`set_by='agent'`, and the worker would have re-blocked it sixty seconds later.
So the worker keeps one row per child, schedule and category
(`schedule_state`) holding the key of the window it has taken responsibility
for. Finding that window unblocked after it had asserted means a person did
that, and it records a release against that same key. The key is the schedule
id plus **the date the window started**, so the release cannot leak into
tomorrow night and nothing has to clean it up.

**Earning time cannot buy a way past bedtime.** This one was actually broken.
`genkan bonus` and `genkan earn` ended with `internet <kid> on`, which stamps
`set_by='agent'` over whatever was in the row, bedtime included. So did the
dashboard's chore approval. A quiz passed at half past ten reopened the night.
Both now call `genkan reopen`, which clears an internet block only where
`set_by` is `out-of-time` or `earned-back`. The portal had been doing exactly
that since it was written; the CLI had not. **Time can be earned. Bedtime
cannot be bought.**

**A restart must not restore access.** Two halves. The block is a row in
Postgres and the gateway reconciles the firewall from it every 15 seconds, so a
reboot at eleven comes back blocked without the worker doing anything, and
nothing in the boot path writes to `category_state`. The other half is the
worker's own memory: **an empty `schedule_state` means assert.** A restored
backup, or a fresh state table, cannot be told apart from a parent override
unless the worker has a record of having asserted, so with no record it fails
towards the bedtime being in force rather than towards the child being online.
That direction is the whole point. A parent's release does survive a restart,
because the release is a row too.

**Nothing but the worker touches a block.** The dashboard's `/api/schedule`
writes times, dates and extensions, and then asks the worker to run. The rules
above live in one script and one schema file, not in three places that will
drift.

### Two smaller shapes worth keeping

**The lift is driven off `category_state`, not off `schedules`.** "Anything
still marked `bedtime` that no window in force calls for" survives a schedule
being deleted, disabled or edited mid-window. Driving it off the schedules
table would have left a child blocked by a bedtime that no longer existed, with
nothing left to lift it. That is the shape of an outage nobody can diagnose.

**The time maths takes the moment as an argument.** `schedule_windows(at
timestamptz)` is a SQL function rather than logic in bash, so
`test/schedule-test.sh` can prove a Tuesday, a Friday night and a Saturday
morning at fixed timestamps instead of waiting for them, and so the worker, the
dashboard and the kid portal read one answer rather than three
implementations. It runs in the database's own timezone, which is the same
clock the daily budget rolls over on, so a bedtime and a day boundary cannot
disagree.

`days` is the night the window **starts** on, and an end time earlier than the
start means it crosses midnight. Both are the reading a parent already has:
"Friday night, nine till seven" is one thing, not two.

### Shipped enabled, unlike the IoT timer

`kids-iot-policy.timer` is installed and deliberately left off. This one is
installed and enabled, and the difference is worth stating because the two look
like the same decision.

The IoT policy does something the moment it runs. The scheduler does not: with
no rows in `schedules`, and a fresh install has none, it is a no-op. **The
switch is the data, not the unit.** So the failure to design against is not "a
timer nobody asked for changed something", it is a parent setting a bedtime on
the dashboard and it silently never firing because a unit they have never heard
of was left disabled. A feature that fails silently is worse than one that is
absent, and this one fails at nine at night with a child watching.

### What it still cannot do

The window is per child and per set of days. It cannot say "off at nine, but
half an hour later if they finished their homework", and it has no idea whether
anyone is asleep. A holiday window suspends bedtimes by date; it does not know
about a term calendar and will not learn one. `late` moves the evening only and
leaves the morning where it is, because a child locked out later than a parent
meant is the failure worth avoiding and moving the far end is the only way to
cause it.

## The CLI stops being a superuser (2026-08-30)

An external reviewer read the repo cold, as a cautious parent would, and made
two points that were both right. Some command-line SQL interpolation was still
ungated. And, more seriously: everything Genkan's CLI does ran as the Postgres
**superuser**, on an instance this box shares with unrelated projects.

The second one is the finding, and it is not really about injection.

### Why superuser was the whole game

`psqll()` was `docker exec -i postgres psql -U postgres -d kids_network -tAc`.
A superuser connection can run `COPY ... TO PROGRAM`, which executes a shell
command inside the database container, and it can read and write every other
database on the server. So the distance between "a device label with a quote in
it reached a WHERE clause" and "somebody owns the box" was one statement. The
gates in `bin/genkan` were the only thing in the way, and a gate is a thing that
can be forgotten: the 2026-08-30 review found four sites that had been.

`bin/genkan`, every `bin/genkan-*` worker and the two operator tools that read
the database now connect as **`kids_agent`**, whose grants are one line per
table in `config/db/grants.sql`, each with a comment naming the script that
needs it. It is not a superuser, owns nothing, is a member of no role, and has
no password, so it is reachable only over the local socket inside the Postgres
container. `COPY ... TO PROGRAM` is refused. So is reading a server file,
dropping or truncating a table, deleting a child or a day of history, and making
itself a superuser. `test/db-role-test.sh` proves each of those by trying it.

**Two roles, two jobs.** The obvious shortcut was to put the CLI on `kids_app`,
which already existed. That was the wrong move: `kids_app` is the role the
dashboard and the kid portal hold over HTTP, and the CLI needs writes the web
surface has no business having. Widening the HTTP role to save creating a
second one would have paid for a smaller attack surface in one place with a
larger one somewhere worse.

### Least privilege has to be found, not guessed

The grant list was not written from reading the code. It was written by running
the CLI as the restricted role against a throwaway database and fixing each
`permission denied` with the narrowest grant that made that one command work.
That is slower and it is the only way the list ends up honest: reading the code
tells you what the scripts appear to touch, running them tells you what they do.

A useful thing fell out of it. Views in this schema are owned by the loader, so
a view runs with its owner's rights on the tables underneath: `SELECT` on
`device_policy_effective` is enough, and `kids_agent` needs no rights at all on
`device_class_policy` or `device_policy` to read it. Several tables stayed off
the list entirely because of that.

### What stays on the superuser path, and says so

Creating the role and loading the schema (`config/db/load.sh`), pinning the
database timezone and applying the grants (`deploy.sh`), rebuilding the public
demo from nothing (`demo/reseed.sh`), and taking or restoring a dump
(`genkan-upgrade`, `genkan-rollback --with-db`). Each is work a least-privilege
role must not be able to do for itself, each is commented at the call site with
the words SUPERUSER PATH and the reason, and the demo one only ever talks to a
throwaway container with a made-up family in it. The convention is the point:
a superuser connection in this tree has to justify itself in a comment, so the
next one is a decision rather than a habit.

### The database is also closed to the rest of the server

Postgres lets `PUBLIC` connect to a new database by default, so any role on this
shared instance could open `kids_network` and read the catalogue. Only
`kids_app`, `kids_agent` and a superuser may now. The mirror of that, fencing
`kids_agent` out of other projects' databases, is deliberately **not** done:
that would mean editing an ACL Genkan does not own, on a server other people's
production runs on. It is written down in `docs/OPERATIONS.md` as a one-line
thing a household can choose to do, with the caveat attached.

### And the rest of the interpolations

Fifty-five argument sites are now gated that were not. Twenty-four in
`bin/genkan` alone: all four values in the audit trail, the id, category and
boolean in `setcat_id`, the signed minutes and the reason in `addtime`, the
child id in `ensure_day`, `remaining`, `spend`, `time`, `grant` and both guest
verbs, and the MAC or address and the optional reservation in `assign` and
`infra`. Then ten in `genkan-iot-policy` (device ids, the vendor id, the vendor
names that become nft set names, and the island subnet from `config.env`), six
in `genkan-catmeter` and four in `genkan-servicemeter` (the category, the
address off an nft counter, the byte count and the child id), three in
`genkan-report` (both week bounds and the child id), two in `genkan-classify`,
and one each in `genkan-alerts` (the lookback window), `genkan-devicescan` (the
neighbour list), `genkan-quiz`, `genkan-quiz-suggest`, the gateway's `alert()`
severity and `deploy.sh`'s timezone.

Three rules came out of doing it.

**An id from the database is still an argument.** Most of these values are read
back out of Postgres, not typed by a parent, and the temptation is to trust
them for that reason. That is the assumption that turns one bad write into a
second injection, so `ck_id` is applied to every one of them.

**Gate before you query, not beside the statement.** `genkan assign` checked its
optional reservation next to the statement that used it, which sat after the
person lookup. So whether a bad reservation was refused depended on whether the
person existed. A gate whose answer depends on the data is not a gate. Every
argument is now checked before the first connection is opened.

**Where a value cannot pass a gate, quote it, do not widen the gate.** The
vendor names and alert details that legitimately carry spaces and brackets go
through quote-doubling at the call site. Widening `ck_text` to admit them would
have loosened it for the forty places that do not need it.

## The family iPad had nowhere to live (2026-08-30)

Tim: "I've got an iPad that basically all the kids use, and also the smart TVs
in that category. We do want to have maybe tick boxes to say that these devices
get killed during dinnertime. That can be a button that is just complete
outage, all devices off. Obviously, if we've got some appliance devices they
wouldn't get included, but kid devices would."

An outside reviewer put the same thing more sharply: a television does not
belong to one child, and Genkan identifies the device, not the person holding
the remote.

Until now that iPad had two homes and both were wrong. Give it to one child and
that child pays for the family film out of their own minutes, and the parent
finds out on Sunday when the digest says the seven year old watched four hours.
Give it to nobody and it escapes every budget, every filter level and every
control there is, which is the worse of the two.

### A fifth class, not a flag on the fourth

`shared` joins `personal`, `iot`, `appliance` and `infra`. It is a class rather
than a boolean on `personal` because the three facts that follow from it are all
different from a personal device's: no owner ever, a filter level of its own,
and a sweep membership the parent chooses. A boolean would have meant every
query that says `category='personal'` growing an `OR`, and there are eleven of
them across `bin/` and `dashboard/`, each one a chance to forget.

The shape falls out of that. `child_id` is always NULL on a shared device, so
`people_devices`, `genkan-meter`, `genkan-adguard-clients` and the weekly digest
skip it by construction rather than by remembering to exclude it. The one thing
that had to be added rather than inherited is filtering: a device with no owner
has no tier, and a device with no tier falls through to the AdGuard household
catch-all, which blocks ads and malware and nothing else. So `devices` gained a
`policy_tier` of its own, a shared device gets its own AdGuard client named
after it, and filing something as shared defaults it to Standard. An unfiltered
television in the lounge is a worse outcome than a wrongly billed one, and the
unsafe answer should never be the one a parent gets by not choosing.

### NULL means "the default for this class"

The two tick boxes are `caught_by_dinner` and `caught_by_house_off`, and both
are nullable rather than `NOT NULL DEFAULT true`. NULL means "whatever this
class does by default".

That buys two things. Re-filing a phone as a shared device picks up the shared
defaults instead of dragging an answer about a phone across to a television. And
the Devices page can say **(default)** honestly, rather than drawing a ticked
box that claims the parent decided something they never touched. The brief asked
for a shared device to default into the dinner pause *and ask the parent*; a
tri-state column is what "and ask" looks like in a schema.

Defaults per class: personal in both, shared in both, and `iot`, `appliance` and
`infra` in neither, always. A whole-house cut that leaves the family television
streaming is not a whole-house cut, so shared defaults into that one too, and
the page marks it as a default and invites the change. The kitchen display that
plays music through dinner is one untick.

### The iron rule got a second home, and both are computed

The existing guard was `ips_in_scope()`: only `personal` addresses come out of
it, so no scope can reach a lock or a camera. Two tick-box columns are a new way
to break that, because a row can now *say* the camera goes off at dinner.

So the answer is not the column. `device_sweeps` computes it, and forces `false`
for `iot`, `appliance` and `infra` whatever the columns hold. A hand-edited row,
a bad migration or a future bug in the dashboard cannot put the front door lock
in a dinner pause, because the value it would have to change is not stored
anywhere. `test/schema-test.sh` proves it the only way worth proving it: it puts
one device of every class on the wire, forces both columns ON for all of them,
and checks the three that must never be cut are in neither sweep.

The dashboard refuses the tick as well, so a parent is told rather than left
thinking they changed something. That is a courtesy, not the guard.

### The whole-house cut writes nothing, and lifts itself

The obvious way to build "all devices off" is to write a block against every
device. The obvious way that goes wrong is a parent pressing it on the way out
the door with nobody home to press the other one, and Tim asked what happens
then before he asked for anything else about it.

So no rows are written against any device at all. `house_state` holds a single
timestamp, `off_until`. The `blocked_device_ips` view reads the clock. When the
moment passes the addresses simply stop being in the set on the gateway's next
fifteen-second reconcile. There is no worker to fail, no timer to install, and
nothing left behind to go stale: the cut cannot outlive the reason for it,
because the reason for it *is* the clock. `genkan house on` is the same single
UPDATE. Default sixty minutes, capped at a day.

Ending a cut early takes out only the addresses nothing else still says should
be blocked, so `house on` cannot hand the internet back to a child who is out of
time or who was switched off separately.

`house-off` is a scope in `ips_in_scope()` but deliberately NOT in `bin/genkan`'s
scope list, so `genkan off house-off` is refused. A whole-house cut with no
expiry is exactly the foot-gun this design exists to remove, and leaving a second
door to it open would have put it straight back.

### A shared device needed block state the reconciler could see

`category_state` is keyed on a child, and the gateway rebuilds `@kids_block`
from it every fifteen seconds. A shared device has no child, so a block written
straight into nftables would have been scrubbed on the next tick, and `genkan
dinner` would have turned the television off for fifteen seconds. `device_state`
is the same idea keyed on the device.

While moving that query into the database (`blocked_device_ips`) two things came
out of the old one in `gateway/entrypoint.sh`. It joined on `child_id` alone
with no class check, so a camera that had somehow been handed to a child would
have gone dark with them; nothing in `bin/genkan` can produce that row, but the
iron rule should not depend on that staying true. And `reconcile_set` could not
tell an empty answer from a failed query: a view the image expects but the
database has not been given yet produced no rows, which read as "nothing should
be blocked", and the next line flushed `@kids_block` and handed every cut-off
child the internet back. A failed query now changes nothing.

### What is not built: a shared budget

A shared device has no clock of its own. It is filtered, it is swept, and it
costs nobody any minutes, but there is no daily allowance for the family
television and no "the iPad has had two hours today".

That was offered as optional and it is genuinely a lot more work, so it is not
half built. Everything about time in Genkan is keyed on a child: `time_ledger`
and `time_remaining`, `genkan spend` and `genkan bonus`, `genkan-meter` walking
children rather than devices, `category_budgets`, the earn and quiz paths that
add minutes back, and the captive portal that explains to a named child what
happened and what they can do about it. A device-level budget is a second full
metering path through every one of those, not a column, and it also has to
answer questions a per-child budget never asks: does the television's hour reset
at midnight or roll, can a child spend their own minutes on it, and who does the
portal address when nobody owns the device it is showing.

A budget that silently does not enforce is worse than no budget at all, so:

**Next step, written down rather than done.** A `device_budgets` table mirroring
`category_budgets`, a `device_usage` day ledger, a device branch in
`genkan-meter`, a `genkan spend-device` verb, and a portal page for a device
with no owner. Roughly the size of the metering work in METERING.md, and it
should be done as one piece with tests, not bolted on.

## Anyone should be able to teach something, and model aeroplanes count (2026-08-30)

The ask was plain:

> "Just make sure you build it in a way that's easy for other people to
> contribute to, because there are all sorts of people that have got good things
> to teach. It could just be how to make model aeroplanes and how to paint,
> stuff that's outside the curriculum but still valuable life lessons."

Two things had to change for that to be true. A bank was a bare JSON file of
questions: no author, no licence, nothing about who it was for, and nothing a
child could read before answering. And the only way to get one to a household
was to put it in `portal/quizzes/`, which is tracked in git, so somebody else's
content arrived by repository update and left the same way.

### A package is a bank plus a manifest, in one file

The format is the existing bank format with one optional `package` block on top:
`author`, `licence`, `description`, `tags`, `sources`, and an optional
`read_first` page. Nothing was renamed and nothing was moved, so forty-one of
the forty-two banks that ship with Genkan pass every package check unchanged,
manifest aside. The forty-second fails on an explanation of 404 characters, which is a real
pre-existing bug rather than a format problem: the `quiz_bank_questions`
constraint stops at 400, so that bank could never have been installed into the
database anyway.

**One file, because one file is the thing a person can actually send.** It can
be emailed, attached to an issue, dropped in a folder, or put in a pull request
by somebody who has never used git. Anything that needed a directory, a
manifest file and an archive would have cut out most of the people this is for.

Nesting the manifest under one key rather than adding six top-level fields is
what makes the two formats the same format. A bank with no `package` block is a
package with no manifest, and the validator says so as a note rather than an
error unless you pass `--strict`.

### Installed packages live in the database

Same reasoning as the dashboard's own bank editor: `portal/quizzes` is tracked
in git and a `git pull` would delete a family's content. So
`bin/genkan-pack install` writes to `quiz_banks`, `quiz_bank_questions` and a
new `quiz_packages` manifest table, and `portal/quizzes/community/` becomes a
**shelf** rather than a live directory. The portal reads only `*.json` at the
top of `portal/quizzes`, so a package sitting on the shelf is invisible to every
child until somebody says yes to it.

Installing is a terminal command and not a dashboard button, on purpose. It is a
stranger's writing going in front of a child, and that should take a deliberate
act by somebody who has read it.

### The whole package goes in as one jsonb value

`install_quiz_package(jsonb, ...)` takes the entire package and does the work
inside one transaction. Three reasons, in order of how much they mattered: a
package can never land half in; there is one string to quote instead of
hundreds, which is the difference between one quoting bug and forty; and the
existing constraints in `schema-quizbanks.sql` apply to a stranger's content
exactly as they apply to a bank a parent typed.

It is `SECURITY DEFINER`, which arrived for a better reason than convenience.
`config/db/grants.sql` had just moved the CLI onto `kids_agent`, a role with no
DDL and no write access to the quiz tables. Installing a package as that role
would otherwise have meant granting INSERT, UPDATE and DELETE on `quiz_banks`
and `quiz_bank_questions`, which is far more than the job needs. One narrow
audited function is less privilege, not more. `remove_quiz_package()` refuses
any bank that did not arrive as a package, so it cannot delete a bank a parent
wrote on the dashboard whatever id it is handed.

### A package is hostile input, and that drove most of the design

A stored cross-site scripting hole in the kid portal, arriving through a quiz in
a pull request, would be the worst bug this product could ship: it would run in
the portal's origin, on the island, on the machine a parent believes is the
safest thing on their network. So there are two independent defences and
`test/package-test.sh` proves them separately, which is the only way to know
they are independent.

`tools/validate-package.mjs` treats every string as hostile. The rule that does
most of the work is deliberately one rule, so it can be explained to somebody
who is not a programmer: **`<`, `>` and `&` have to stand on their own, with a
space either side.** "7 < 8" is fine, "salt & pepper" is fine, and `<script>`,
`<img`, `&amp;` and `&#60;` are all gone. On top of that: no invisible or
right-to-left characters, no `javascript:` or `data:` URLs, no event handler
names, sizes on every field that match the database columns, and links that must
be https and must point at a domain already on the reading list.

The reading list rule is not gatekeeping. A child on the Read up page is usually
a child who has run out of time, and their device can reach the portal and about
forty reference sites. Any other link is dead on arrival at the exact moment it
was needed.

One exception was earned by real content. The arrow `->` is how every chemistry
bank in the repo writes a reaction, and four banks broke on it. Telling a
science teacher to stop writing `2H2 + O2 -> 2H2O` would have been the rule
making the product worse, so the arrow is removed before the test runs. It
cannot close an HTML comment the rule will not let anybody open.

The second defence is that the portal escapes everything anyway. Part 3 of the
suite forces a payload straight into the database by hand, past the validator
and past the CLI, then renders it with the `esc()` function lifted out of
`dashboard/portal.mjs` at run time rather than copied, and asserts that no tag
survives that the test did not write itself. Reading the function out of the
real file is what makes the test fail if somebody ever weakens it.

### Pictures are not supported, and saying so was the decision

A painting module wants a colour wheel. A model aeroplane module wants a photo
of a wing section. Neither can have one, and adding an `image` field that
silently did nothing would have been worse than the gap.

Three real obstacles. The portal builds HTML strings inside the island's netns
and has no static file directory or asset pipeline. A link to an outside image
fails to load for exactly the child who needs it, because they can only reach
the reading list. And embedding images in the JSON turns a 60 KB package into
several megabytes, which stops being a thing you can attach to an issue.

What it would take is written down in `docs/CONTRIBUTING-CONTENT.md`: an asset
directory served from inside the island, a per-package size budget, a type
allowlist with file contents checked rather than trusted, a way to carry binary
files through a pull request, and a rule for what happens to an installed
package's images when it is removed. That is a piece of work, not a field.

What can be done today is to write the picture in words and point at a diagram
on the reading list. The worked example teaches colour mixing with no colour
wheel on the screen at all, which is evidence that this survives better than it
sounds.

### The dashboard alert was deliberately not built

The ask ended with parents getting alerts about packages an AI thinks would suit
their children. Building a convincing fake of that would have been easy and
wrong.

What was built is the part that is real: the Learn to earn screen lists the
packages installed on the box and the ones sitting on the shelf, with the author
and the licence on each, and a table that says in plain words what is built,
what is not, and what is not supported. The "not built" row names the missing
piece rather than describing it in the present tense.

The important half is the shape the missing piece has to take. **Genkan has no
telemetry and calls no cloud**, so this will never be a service that watches a
family and recommends things to them. The evidence half already exists and calls
nothing: `bin/genkan-quiz-suggest <child>` reads the household's own database
and prints a briefing, `bin/genkan-pack list` prints the shelf, and
`docs/runbooks/quiz-suggestions.md` gained a step 8 telling an agent to check the
shelf before writing anything and to recommend rather than install. The matching
is done by an agent the parent runs, on the parent's box, with the parent
pasting the briefing in. That is not a limitation to engineer away later. It is
the design.

## The slow lane: why turning it down beats turning it off

Added 2026-08-30. The idea is borrowed honestly: Firewalla ships "disturb"
rules, which degrade an addictive service instead of blocking it. It is the
best idea in the competitive landscape and it fits Genkan better than it fits
Firewalla, because Genkan's whole position is that the household should be able
to explain every decision to the child it lands on.

### The argument

A hard block is a confrontation. The video stops dead, the child comes to find
you, and you have the argument this product exists to avoid. You have also
taught them very little: the lesson of a wall is that somebody else controls
the wall, and the natural response is to look for a way around it.

A slow lane is a different lesson. The video still plays, it just buffers.
Scrolling stutters. Nothing announces itself as a punishment, and after a few
minutes the child gets bored and goes and does something else. They stopped
because it stopped being fun, which is exactly the judgement we want them to
learn to make on their own. Nobody was told no, so there is nothing to resent
and nothing to push against.

It is also much harder to game. A block is a binary you can look for a bypass
to. A slow lane just feels like a mediocre evening on the internet.

### Why it is a state on `category_state`, not a table of its own

"Slow" is not a different kind of control from "off". It is the gentler setting
of the same one. So it is a `speed` column on the row the block already lives
on, and a category is in exactly one of three states:

    off    blocked = true                    the hard cut, unchanged
    slow   blocked = false, speed = 'slow'   policed down, never cut
    full   blocked = false, speed = 'full'   the default

One row, one place to read, and the ordering falls out for free: a dropped
packet is never policed, so "off" always wins over "slow" without any code
having to say so. A parallel table would have needed a rule about which one
won, and that rule would have been wrong somewhere.

### Why nftables and not `tc`

`tc` is the obvious tool and it was rejected. It would have meant a second
enforcement plane, with its own state, its own reconciler and its own way of
disagreeing with the firewall about who is being controlled right now. Genkan's
whole architecture is that Postgres holds the desired state and the firewall is
a projection of it, reconciled every fifteen seconds. Rate limiting in
nftables lives in the same ruleset, is rebuilt by the same loop and is proven
by the same test suite.

It is policing rather than shaping, and that is a real trade: a policer drops
packets instead of queueing them, so a throttled connection is lossy as well as
slow. For this job that is a feature. Loss is what makes a video player give up
and show the spinner, which is the whole effect we are after.

Per device, not per household: each rule uses a `meter` keyed on the island
address, so two throttled children get a slow lane each rather than fighting
over one bucket.

### 256 kbit/s, and why that number

Measured in the test rig rather than guessed. At 32 kbytes/second with a 64
kbyte burst, a sustained pull settles at 250 kbit/s, and the burst lets a small
page arrive at full speed before the policer bites.

At that speed a chat message, a search result and a small page all still
arrive. YouTube at its lowest quality wants more; Netflix wants about twice it.
So messaging and reading survive and video cannot hold a stream at any quality.
Gameplay is usually under 150 kbit/s, so a game mostly still plays while
everything it wants to stream in stalls. The asymmetry is the point: the small
things you might genuinely need still work, and the things designed to hold you
for three hours become miserable.

It is settable (`genkan slow-rate`, 32 to 9999 kbit/s) because households and
connections differ. There is a floor because below about 32 kbit/s TCP struggles
to make progress at all, and at that point it is a broken connection rather
than a slow one, which is the failure the whole feature is trying to avoid.

### The cliff or the slope, and why the default did not change

Running out of time can now drop a child into the slow lane instead of cutting
them off. The evening tails off rather than ending mid-sentence, and earning
minutes back puts them straight back to full speed.

It defaults to `cut`, which is what Genkan has always done. Changing what
happens when a child's time runs out is a change to somebody's household
routine, and shipping that as the side effect of an upgrade would be wrong. A
household has to choose the slope: `genkan slow-timeout slow`.

### The child is told, in plain words

A network that is slow on purpose and says nothing about it is just a broken
network. A child who believes the wifi is broken will go and "fix" it: reboot
the router, change their address, borrow a hotspot. That is worse than a block
in every direction, and it is dishonest, which is the part that matters most.

So the portal says it. It names the slow lane, names which categories are in
it, says the number, and says it is deliberate. When it is the out-of-time
slope it says so and points at the ways to earn minutes back. The page itself
is served from the input hook rather than the forward hook, so it always loads
at full speed: the explanation is never the thing that is slow.

### The safety net is never slowed

`@kids_allow` is accepted at the top of the throttle chain, in both directions,
above every policing rule. A child in trouble reaching a help line over a
deliberately crippled connection would be the worst failure this project could
have, so it is proven by a test that throttles the exact category the help line
sits in and then checks it still runs at full speed.

Smart home, appliances and infrastructure are never slowed either. The view the
gateway reads can only return a device filed as `personal`, so a camera or a
smart lock cannot be throttled even if it has somehow been handed to a child.
Same iron rule as the block sets, same guard, in the database rather than in a
script.

### What was deliberately not built

A category that goes over its own budget is still a hard block. Only the
whole-day time budget has the cliff-or-slope choice so far. Doing both would
have meant two settings that look the same and behave differently, and there is
no evidence yet about which one a household actually wants.

## Version numbers are dates, and an upgrade undoes itself (2026-08-30)

An outside review called Genkan "an impressive working prototype rather than a
finished household appliance" and listed what was missing: a reliable
installer, automated upgrades and rollback, a release process, compatibility
documentation. Two of those are the same problem. There was no version number
anywhere, so nobody could say what they were running, and there was no way
back, so an update was a one way door.

That second half is the serious one. This software sits between a household
and the internet. A bad update does not mean a broken app. It means the
children cannot do their homework and the parent cannot fix it, because the
dashboard is down too. Rollback here is not a nice to have.

### Dates, not semantic versioning

`VERSION` holds `2026.09.0`: year, month, patch.

Semantic versioning answers "will this break my code", which is the right
question for a library with programmers downstream. Genkan has none. It is one
repository, deployed one way, on one box, by a family. The question a household
actually asks is "am I running something old", and a date answers that with no
changelog, no comparison and no internet connection. A parent seeing
`Genkan 2025.03.0` in 2026 has learned something. A parent seeing `Genkan 1.4.2`
has learned nothing.

The one change that genuinely breaks an upgrade is a database change, and a
major version bump is far too blunt a way to say so. That gets said per release
instead: `genkan-upgrade check` calls it out before anybody agrees to anything,
and docs/UPGRADING.md says what to do about it.

Rejected: plain dates (no room for a fix inside the same month), build numbers
(meaningless to a parent and to us), codenames (useless down the phone).

The VERSION file names the release being prepared, not the last one shipped, so
between releases a box is running something that is not either. The tooling
says exactly that rather than pretending, because a version number that lies is
worse than no version number.

### The order of operations in an upgrade

Not negotiable, and each step exists because of what it prevents:

1. **Check the new version before switching to it.** The firewall ruleset has
   to parse, the schema has to load into an empty database, every script has to
   be valid shell. All three run against the new code in a throwaway git
   worktree while the live box carries on. A bad release is caught with the
   household still online and never noticing.
2. **Snapshot before changing anything.** A `pg_dump`, the current commit, and
   any uncommitted edits (via tools/worktree-snapshot.sh, which already
   existed for exactly this reason and was reused rather than reinvented).
3. **Apply, then ask the box whether it is working.**
4. **Put the old one back automatically if it is not.**

Step 4 is the point of the whole exercise. A parent at 9pm should not have to
learn what a git commit is.

### The undo tool travels inside the snapshot

`genkan-upgrade` copies `genkan-rollback`, `genkan-health` and the shared
library into the snapshot directory before the switchover, and it is that copy
which runs an automatic rollback. If the new version is broken enough to fail
its health check, its own rollback script is the last thing that should be
trusted to be the fix. This cost four lines and removes an entire class of
"the recovery tool was part of the thing that broke".

### The database is NOT restored automatically

An automatic rollback puts the code back and leaves the database alone.

The temptation was to restore both, because that is the cleaner mental model.
It is also the wrong call. A restore is a restore: everything since the
snapshot goes, and on a household gateway "everything since" means minutes the
children earned, quizzes they passed, chores they claimed. Losing an evening of
a child's earned time to fix a problem that was only ever in the code is its
own harm, and it is a harm the child feels rather than the parent.

So the code goes back on its own, and the database only ever goes back when a
person deliberately asks with `--with-database` and types ROLLBACK in full.
The cost of that choice is honest and documented: a release that drops a
database column cannot be rolled back from with code alone, and the release
notes have to say so. docs/UPGRADING.md carries that limit in the same plain
language as everything else, rather than implying a time machine.

### The health check is read only, and says what it cannot know

`bin/genkan-health` is what the upgrade trusts and what a worried parent runs.
Those two audiences want the same thing: one honest answer. It puts real
questions on the wire (a DNS query and an HTTP request from inside the island's
network namespace, because from the host there is no route to either) rather
than checking that processes exist, since a resolver that is running but not
answering looks identical from the outside to one that is fine.

It writes nothing. That is a rule and not a habit: it is the tool that gets run
when things are already going wrong, and a diagnostic that changes state can
make things worse.

It also says out loud what it cannot tell you: that the broadband is up, that a
child's laptop is on the right wifi, that the filtering caught everything. A
green light that quietly overclaims is how somebody stops trusting the light.

### The proof

test/release-test.sh clones the repo into a temp directory, invents two
releases, points every path at a throwaway, upgrades, breaks the health check
on purpose, and asserts that the tooling put the old version back with nobody
watching. The claim "your internet comes back by itself" is worth nothing
untested, and it cannot be tested on a household's own gateway because the test
is the outage.

## Alerts nobody was looking at (2026-08-30)

Genkan raised alerts and did nothing with them. A device nobody had claimed, a
camera that was not actually restricted, a Tor or self-harm signal: all of them
landed in a table and waited for somebody to open a dashboard. A parent could
learn on Saturday that something concerning happened on Wednesday. Rival
products push to a phone, and the ones that matter here are the safety signals.

**The constraint came first.** Genkan has no telemetry and talks to no cloud,
and notifications are exactly where a product like this starts leaking. So a
route is the household's own box POSTing a message the household worded, to an
address the household typed in, over a route the household can delete. There is
no Genkan server, no account and no opt-out to find, because there is nothing to
opt out of. With no routes, nothing is sent to anybody, and that is what a fresh
install does.

**Two routes properly, not four badly.** ntfy and a webhook ship with tests.
Email and a first-class Home Assistant route are declared in the schema and
**refused by the worker**, with a message saying where the code would go. A
half-built route that accepts a configuration and then never sends anything is
worse than no route, because a parent believes they are covered.

### The wording is the feature

A push notification is read out of context: on a lock screen, in a queue,
possibly in front of the child it is about, possibly in front of somebody
reading over a shoulder. So the rule is that **the notification says something
needs your eyes and where to look, and the detail stays on the dashboard at
home**. The self-harm alert is the one the design is bent around:

> **Genkan: worth a quiet check in**
> One thing today needs your eyes, and it is a care thing, not a trouble thing.
> The detail is on the Genkan dashboard at home. Read it somewhere private.

No child's name, because naming one is an accusation in front of whoever is
standing there. No site, and not even the category, because "self-harm" on a
lock screen tells a passer-by or a sibling something that is the child's to
tell, and freezes a parent in public with nothing they can do. "A care thing,
not a trouble thing", because the first ten seconds of that evening's
conversation are set by the first thing the parent read, and
`docs/tor-and-safety.md` has been clear from the start that the response is a
conversation and never a punishment. And "read it somewhere private", which is
the one instruction that actually matters.

**The wording lives in the database, not in the script.** `notify_wording` has a
row per category with `name_ok` and `detail_ok` columns, both false for every
sensitive category, and a route's `include_detail` can only widen as far as
`detail_ok` already allows. So the rule is enforced by a column rather than by
remembering, a reviewer can read the whole set in one query, and a household can
change the words without editing code. A category nobody has worded yet falls
back to "something needs a look", which names nobody and quotes nothing: a new
alert type is never assumed harmless enough to put on a lock screen.

### The four promises, and where each one actually lives

- **Never twice.** `notify_sent` has `UNIQUE (route_id, alert_id)`. The
  constraint is the mechanism, not the code around it: two overlapping runs
  cannot both send, because the second INSERT loses. A duplicate safety alert at
  2am is how a parent learns to ignore them.
- **One buzz.** Alerts group by category, so twelve unknown devices is one
  message saying "12 devices". Then urgent and warn each keep their own message
  and their own words, and only `info` collapses into a summary, because a
  safety signal buried inside "4 things need a look" is a signal nobody reads.
- **Quiet.** A new route defaults to `warn`, so a chore waiting for approval
  never fires. Quiet hours hold the ordinary; urgent goes through unless a
  household turns that off. A 12 hour horizon retires anything older unsent, so
  a database restore, or a route added on a Saturday, cannot fire a week of
  history at somebody's phone.
- **Never lost.** Rows are written to `notify_sent` only *after* a send
  succeeds, so a route that is down writes nothing and the alert stays
  unacknowledged and goes next time. The worker exits 0 whatever happens.

### Three things the build itself taught us

**A tab is IFS whitespace.** Every other worker in `bin/` reads psql output with
`IFS=$'\t' read`. Bash treats space, tab and newline as IFS whitespace *even when
IFS is set to exactly one of them*, so two adjacent tabs collapse into one and
every column after an empty field shifts left. A route with no token was reading
its rate limits out of the wrong columns and comparing an integer to `f`. The
fix is 0x1f, the ASCII unit separator, which is not IFS whitespace.

**`psql -tAc` prints the rows and the command tag.** A statement with
`RETURNING 1` returns `1` on one line and `INSERT 0 1` on the next, so the
`| grep -c 1` idiom this repo uses in several places reports double what
actually happened. `grep -c '^1$'` is the fix. `bin/genkan-alerts` had the same
idiom and the same overcount; fixed on 2026-08-30, and `test/alerts-test.sh`
now proves one new alert is reported as one.

**Secrets do not belong on a command line.** An ntfy topic name *is* the
password. The sender is Python rather than curl for exactly that reason: the
target and the token arrive in a child process's environment and never in
`argv`, where every user on the box can read them out of `ps`. The sender also
scrubs both out of any error string before returning it, because urllib puts the
whole URL in an exception message and that message ends up in the journal and in
`notify_log`. The dashboard shows a route's host and never its path.

## A check that cannot run must never look like a quiet night

**2026-08-30.** `genkan-alerts` is the path that turns "a child looked up a
self-harm site" into something a parent sees. It stopped working for a day and
nothing said so.

The cause was three lines of prose. A bash comment was written inside a
double-quoted SQL string, and `#` is not a comment inside double quotes, so
every run posted the comment to Postgres, got `syntax error at or near "^"`,
matched no rows, printed `genkan-alerts: nothing new` and exited 0. The unit
that runs it recorded success once a minute for a day. The previous entry in
this file even mentions the script by name, and still nobody noticed, because
the only symptom was the *absence* of alerts and absence is what a good night
looks like.

Three things changed, and the second is the one that matters.

**The comment moved out of the string.** A one-line fix to a one-line mistake.

**A failed query is now loud, and loud in the right place.** The script keeps
its stderr, checks for `ERROR`, and refuses to report calm. It exits non-zero,
but the exit status is not the surface: the unit runs it as `ExecStartPost=-`
so that a broken alert check cannot fail the DNS ingest that feeds it, which
means systemd ignores the status by design. So the failure is raised as an
`alert-check` alert of its own, urgent, where a parent already looks, and the
next good run retires it. This is the same shape as the `dns-ingest` alert, and
the pair of them now cover the whole path: if the log stops arriving, or the
check over it stops running, the dashboard says so.

**A scanner, because the next one will look just as right.** The comment was
legal bash and read perfectly well in an editor. `tools/lint-sql-comments.py`
sweeps every script for a `#` line inside a SQL string and runs as part of
`test/alerts-test.sh`, which also proves a flagged domain still raises exactly
one alert, that the same flag twice in a day raises only one, and that a broken
query raises the alarm rather than reporting nothing new.

The general rule this leaves behind, worth applying to anything else in `bin/`
that reports on the absence of a thing: **a check that cannot run must not be
able to report the same result as a check that ran and found nothing.** Where
those two are indistinguishable, the quiet answer is the dangerous one.

For the record, the household lost nothing. Re-running the check over the whole
outage window found no flagged look-up in it.

## A list nobody applies is not a blocklist

**2026-08-30.** `genkan-tor-sync` fetched the public Tor relay list, wrote 7299
addresses to a file and rendered an `nft -f` snippet, and `kids-tor-sync.service`
piped that snippet into the gateway. Measured on the live box, the `@tor_nodes`
set held zero addresses, so the three reject rules in `kids.nft` that use it
matched nothing and a stock Tor Browser would have connected.

The apply step was not missing. It was skipped, every single time, by its own
guard:

    docker exec hearth-gw nft list set inet kids tor_nodes >/dev/null 2>&1 \
      || { echo "gateway has no tor_nodes set yet, skipping apply"; exit 0; }

The reasoning was sound: a running gateway image might predate the set, and a
fetch that succeeded should not be reported as a failure because of that. What
it missed is *when* this unit runs. `deploy.sh` starts it immediately after
recreating the gateway, which is exactly the two minutes the gateway spends in
its segment-guard wait with no firewall loaded at all. So the guard was
guaranteed to fire, the apply was guaranteed to be skipped, and the unit was
guaranteed to finish green. The journal on this box: three runs, three skips,
zero applies, three lines reading `Finished kids-tor-sync.service`.

A guard that cannot distinguish "too early to apply" from "this will never
apply" is not a guard, it is a way of not noticing.

**The addresses now go into Postgres**, and the gateway rebuilds `@tor_nodes`
from there at startup and hourly, exactly as it does for every other set it
enforces. That is not a new mechanism, it is the mechanism this project already
had and this one list was not using. It is also what makes the fix durable: a
set the gateway rebuilds from the database cannot drift out of force, because a
restart puts it back rather than losing it.

The file and the snippet are kept. The file is the diffable audit trail, and
the snippet is what you apply by hand on a box with no database.

**The second `ExecStart` is gone rather than fixed.** A second writer for one
set, racing the gateway's own reconcile and depending on a readiness check
being right, is worth nothing next to the database the gateway already reads
and already rebuilds from after every restart.

**`genkan-health` was the second half of the problem**, and the more important
half. It reported "the Tor relay list is current" every day, and it was telling
the truth about the only thing it was looking at: the modification time of a
file. It now asks the firewall how many addresses it is holding, and only asks
about the file's age once the answer is more than zero. A check that measures
the input to a system and reports on the output of it is worse than no check,
because it is believed.

`genkan-tor-sync status` gained the same distinction, and prints all three
answers separately: what the file has, what the database has, and what the
firewall is actually enforcing.

## grep -q and pipefail disagree about what success means

**2026-08-30.** Filling `@tor_nodes` with 7299 addresses pushed the ruleset past
64KB, and `genkan-health` immediately began reporting a complete firewall as
incomplete, naming the three device lists the iron rules depend on. Nothing was
wrong with the firewall.

    printf '%s' "$rules" | grep -q "set kids_block {" || missing="$missing $s"

`grep -q` exits the instant it matches. The producer is then still writing into
a pipe with no reader, so it dies of SIGPIPE with status 141, and `set -o
pipefail` promotes that to the status of the whole pipeline. **A successful
match reports failure**, and only once the data outgrows the pipe buffer, which
is why a change to the Tor list appeared to break the firewall check.

The split in the symptom is the tell, and it is worth remembering: `nft list
table` prints the sets first and the chains last, so every set check failed and
every chain check passed. The chain checks were not more correct, they were just
further down the output, giving `printf` time to finish before `grep` matched.

Bash's own matching has no pipe, no second process and no race:

    case "$rules" in *"set $s {"*) ;; *) missing="$missing $s";; esac

`tools/lint-pipefail-grep.py` refuses the pattern anywhere in a script that sets
`pipefail`, and runs inside `test/tor-test.sh`. Four other places had it. One
was `genkan-upgrade`, checking a test suite's output for `FAIL` before allowing
a release through: there, a SIGPIPE would have read as "no failures found" and
waved a broken release through the gate. It had not fired yet only because the
suite's output was still smaller than the buffer.

This is the second bug in one night whose whole damage was a check reporting
calm it had not established. The first was `genkan-alerts`. Both are the same
mistake in different clothes: **the failure of a check must never be able to
look like the success of a check.**

## The DNS log was twelve hours in the past, so no alert ever fired

**2026-09-02.** AdGuard stamps every query log entry in UTC with a Z suffix.
genkan-dnslog cut the string to nineteen characters and inserted it into a
timestamptz column through a session whose TimeZone is the household's, so
13:19:44Z became 13:19:44 New Zealand time: twelve hours early, for every row
since the first one. Nothing looked wrong. The ingest paged correctly,
because it compared against a maximum that was wrong by the same amount. The
week and trends charts looked plausible, because a whole day shifted by half
a day still looks like a day. What did not work was anything that asked "in
the last fifteen minutes": genkan-alerts, which is the only road from a
flagged lookup to a parent's phone, and which has therefore never fired on
real traffic. Its test passed, because the test writes its own rows with
now().

The ingest keeps the offset now, the 66,819 existing rows were shifted
forward twelve hours with the timer paused, and the first real scan ran on
real rows. The rule, again, and this is the third time this file has had to
say it in a week: **a test that fabricates its own input proves the code
path, not the data.** The alert test now needs a case that ingests one real
AdGuard entry through genkan-dnslog and finds it within the window, and
test/alerts-test.sh will get one.

## Allowed by address, filtered by name

**2026-09-02.** Two requests in one evening showed the limit of allowing
things by address: a school site behind Cloudflare (two addresses shared with
thousands of strangers), and "Google search but not Gmail or the messaging
apps" (Google's search front ends are the same machines as YouTube, Gmail,
Meet and Chat). The firewall's `@kids_allow` set is addresses, because
nftables cannot see a name, so allowing the school or the search page by
address alone would have quietly allowed every neighbour on those addresses
to a child whose internet is off.

So a whole-internet cut now has a name layer too. genkan-adguard renders,
for every address in `blocked_device_ips` (the same view the gateway builds
`@kids_block` from), a catch-all rule that answers every name with the
portal's address, and exempts the allow list: `||` for ordinary rows so
wikipedia.org covers en.wikipedia.org, and an anchored regex for
`category='search'` rows so google.com covers google.com and nothing under
it. The packet door stays open (the firewall still cannot tell one name from
another), but walking through it means putting a name in a hosts file, which
no browser does on its own and which this house pays a bounty for. The
proper close, a proxy that reads the server name out of the TLS hello, is on
the roadmap; Cloudflare's encrypted hello would make it a bigger job than it
sounds.

Two smaller things came with it. `genkan-adguard apply` now hashes what it
rendered and skips the write when AdGuard already has it (and checks
AdGuard's live rule count, so a reseeded AdGuard is not fooled by our stale
hash), which is what lets the meter call it every minute so the DNS layer
follows the packet layer within a minute for the whole-house cut and its
clock, not only for commands that remember to call it. And the "search" rows
are exact hosts, added deliberately one by one: the search page, its
country twin, the SafeSearch alias it resolves to for children, and the
static hosts the page pulls from. Not accounts.google.com, which is where a
sign-in would start.

The rule: **allowing by address is allowing the neighbours; a promise about
a name needs a rule that reads the name.** test/adguard-test.sh proves both
sides for a cut device.

## The reading list survives a cut now, not just on paper

**2026-09-02.** Every document said a child who is out of time can still read
Wikipedia: scope='learn' rows in always_allow, "reachable through a total
cut". The firewall said otherwise. `genkan allow-sync` loaded both scopes
into @kids_allow at deploy, but the gateway's own hourly refresh loaded only
scope='safety' and flushed the set first, so the reading list lasted an hour
after each deploy and then vanished for the life of the box. A comment in
bin/genkan named a kids-allow-sync.timer that never existed. Found because a
parent asked for exactly that promise on the night the devices page broke.

The gateway now rebuilds the set from both scopes and says so in its log
line. The portal's ordinary pages no longer carry a help-line footer (the
parent's call: the dinner-time page is not the place for it); the help lines
themselves stay reachable through every cut, and the "come find me" page
that a Tor or drugs flag turns on still shows them, because that page exists
for a child who may need one.

The rule: **a promise about what survives a cut is a claim about a firewall
set, and only `nft list set` can confirm it.** `genkan allow-status` prints
it; checking it should be part of reading the documents that make the claim.

## Two quiet failures the browser and the shell hid

**2026-09-02.** Both found in one sitting, because a MacBook could not get
online and did not appear on the dashboard.

**The device scanner wrote nothing for three days.** On 2026-08-29 a comment
was added inside genkan-devicescan's SQL: `-- ... can never mean "here right
now"`. The SQL sits inside a bash double-quoted string, so the two inner
double quotes closed the string early. psql received CREATE TEMP TABLE and
the COPY; the INSERT and UPDATEs that follow arrived as stray positional
arguments. No error, exit 0, and `saw 11 device(s)` printed every minute
while `devices` sat at 29 Aug 17:12. New devices never appeared, so they
could not be assigned, so they got the portal. It is the same trap as the
`#` comment that killed the alert path (above), from the other side: the
first rule was "bash does not strip a # inside a string"; the second is "a
double quote inside a string ends it". tools/lint-sql-comments.py now refuses
both, the scanner runs psql with ON_ERROR_STOP and fails its unit if the
write fails, and the CSV writer no longer emits carriage returns into the
hostname column.

**The devices page's Assign button did nothing.** dashboard/household.mjs
builds the page's script inside a JavaScript template literal, and the
house-off confirm text was written with `\n` where the literal needed
`\\n`. The served page therefore contained a single-quoted string broken
across real newlines, one syntax error, and every function declared after it
(including `assign`) did not exist. The browser was the only thing that ever
parsed that script. tools/check-pages.sh now fetches every dashboard page and
runs `node --check` over each inline script, which is what the browser does,
and it runs against the demo dashboard so it needs no household.

The rule under both: **a write or a script that fails must fail visibly, and
the check has to run in the place the failure happens.** A count of devices
seen is not a count of devices written; a module that parses is not a page
that runs.

## The warden remembers where the dongle is

**2026-08-31.** Three times in one night the kids' USB NIC was in neither the
host nor the gateway container: a redeploy recreated `genkan-gw`, and the
container suite restarts it on purpose. The AX88179 does not always return to
the default namespace when a container namespace dies, and the warden's
answer to that has always been a USB reset. The reset needs the adapter's
sysfs path, and the warden found that path by MAC once, at start-up, which
only works while the netdev is visible. So a warden restarted at exactly the
wrong moment (a deploy restarts it) started with no path, could not reset,
and the island stayed down until a person did it by hand.

The path is now written to `/var/lib/genkan/kids-nic-usb-path` the first
time it is seen and read back when discovery fails. The reset also goes to
the device (`2-6.2`), not the interface (`2-6.2:1.0`): de-authorising only
the interface was tried and left the netdev missing, while the device reset
brought it straight back. The rule underneath: **anything the recovery path
needs must be known before the failure, not discovered during it.**

A related one for the runbooks: `genkan-portal` and `genkan-speedtest` share
the gateway's network namespace and are not restarted with it, so after a
gateway restart they point at a dead namespace and the health check says the
children's page is not answering. The warden already restarts AdGuard for
exactly that reason. Restart those two as well, or restart the stack.

## The product is called Genkan

**2026-08-31.** Hearth was a working title, and it was crowded: half a dozen
software projects already wear the name. The product is now **Genkan** (玄関),
the recessed entryway of a Japanese house where street shoes come off before
anyone stands on the floor of the home. From Middle Chinese 玄關, "the hidden
gate": 玄 dark, hidden, profound; 関 barrier, checkpoint. A boundary made of
hospitality rather than defence, which is precisely the register this product
aims for, and a word that has meant "the gate where the outside stops" for a
thousand years.

Capitalised "Genkan" in prose, lowercase `genkan` as the command, the package
and the domain. The site is **genkan.nz**, the repo is
github.com/0800tim/genkan, and the CLI is `bin/genkan` with `kidnet` kept as a
compatibility shim.

The technical names followed the same night, as one deliberate job rather
than a side effect of the documentation sweep: the containers are
`genkan-gw`/`genkan-adguard`/`genkan-portal`/`genkan-speedtest`, the
environment variables are `GENKAN_*`, the working-tree snapshots live at
`refs/genkan/snapshots`, state is under `/var/lib/genkan`, the host-side
units are `genkan-*`, and the demo stack is `genkan-demo`. deploy.sh carries
the one-time migration for a household that deployed under the old names
(config.env keys, the state directory, AdGuard's volumes, the old containers)
and does nothing on a box that never had them. Two things keep the old name
on purpose. The old public hostnames (`hearth.appspurt.dev` and the two demo
hostnames) still resolve and redirect, because they are printed in a pitch
document and a few posts. And `research/` keeps the old name throughout:
those files are dated snapshots, one of them records the naming exploration
itself, and editing history to agree with a decision made later would falsify
the record.

## Content lives in a registry, not in the product (2026-09-02)

The ask, once the shelf held a worked example and the curriculum passed forty
banks: modules are going to arrive all the time, hopefully without every one
needing a contributor to the product. Should they all be in the repo and
pulled from there, or in a central database? The wider hope was a plug-in
space in the manner of Omarchy's marketplace or Shopify's apps, where somebody
writes a woodworking module or a model boat module, families download it, and
a community of learning children grows around it.

**Decision: a public, git-backed registry of signed static files. Not the
product repo, and not a database we run.** The design is `docs/COMMUNITY.md`;
this entry is the why.

### Why not the product repo

Two reasons already recorded in "Anyone should be able to teach something"
and they still hold: `portal/quizzes/` is tracked in git, so a `git pull`
deletes or overwrites a family's content, and content tied to the repo is
tied to releases. A dated release train is the right cadence for a firewall
and the wrong one for a fix to a single wrong answer. There is a third: a
repo holding thousands of questions makes every clone heavier for the parent
who wanted the gateway, and makes content review and firewall review the
same queue, read by the same people, when they are not the same people.

### Why not a central live database

It was the obvious answer and it is the one thing this project cannot build.
A database that every house queries sees which house asked for what and when.
It goes down when we do. It is where an account eventually appears "to make
things easier". `PRIVACY-CHARTER.md` P1 and P2 both forbid it, and the honest
answer to "how do I know you are not watching my kids" (read the code, it
never sends anything) stops being available the moment it exists. The
registry had to be something a household could clone with git and carry into
the house on a USB stick, and something that keeps working if genkan.nz is
gone. Static files, mirrored into the index repo, are that.

### What was decided about the shape

- The product repo keeps a **starter set** so a fresh install teaches
  something on day one with no network: the banks, the reading list, the
  default tiers. Those same items become the registry's first entries, which
  is also the answer to the empty-category problem.
- The **house database holds only what is installed.** Installing is a
  database write through a narrow `SECURITY DEFINER` function per kind, the
  pattern `install_quiz_package()` set. A package is JSON, never executes,
  and removal deletes exactly the rows tagged with its id.
- **Five kinds**, one file each: quiz banks (built), reading-list rules,
  filter rule sets and tier presets, bedtime presets, and project modules
  with steps, materials, evidence a parent confirms, an earn value and a
  badge. Every kind is validated as hostile input with the rules the quiz
  validator already applies, and every kind has a line it cannot cross: a
  package can never touch a `scope='safety'` row, never set `force_dns`
  false, never change who may lift a block, and never carry a link off the
  reading list.
- **Trust is a mechanism, not us.** Pinned hashes in the index, a registry
  signature that means "passed CI and was merged", an optional author
  signature, and a review flag that is a named person saying they read every
  answer. The registry public key ships in the product repo so the first
  fetch is verified against something the box already had.
- **The fetch is a charter change.** P1 lists one outbound request today
  (the Tor relay list). A registry fetch is a second, the same shape
  (download a public file, upload nothing), from the host and never the
  island, only when a parent types the command, and it has to be written
  into P1 in the same pull request that adds it. No counts, no beacon, no
  timer. If the community ever wants install counts, that is opt-in, off,
  identifier-free, a second charter change, and this entry recommends
  against it.
- **The dashboard stays read-only for packages.** The earlier decision that a
  stranger's writing goes in front of a child by a deliberate act at a
  terminal stands. An install button for reviewed packages is a fair ask and
  is recorded as an open question, not quietly built.

### What was deliberately not decided

Whether the forty banks should eventually leave the product repo entirely
and be pinned from the registry instead; whether tier and bedtime presets
belong in the same registry as learning content or in a separate, smaller
one with a higher review bar; and whether `checked` needs more than one name
on it before a package about a country's curriculum gets the flag. Each
needs a real registry running before the answer is worth anything.

Nothing in this entry is built beyond the quiz package. `docs/COMMUNITY.md`
ends with the table that says so.

## Online meant "holds a lease", which is not the same thing at all

**2026-09-04.** A parent looked at his own Devices page and said there were
more things showing as online than there were devices in the house. He was
right. The badge was `last_seen > now() - 5 minutes`, and
`genkan-devicescan` refreshes `last_seen` from the DHCP lease list every
minute, for every device holding a lease. A lease lasts a day. So a phone in
a schoolbag, a Roomba on its dock and a laptop that left on Tuesday all read
as online, and the one column that could have told the truth was sitting
unused beside it.

It now reads `GREATEST(active_at, present_at) > now() - 10 minutes`: the
neighbour table, which only knows a device because it answered on the wire.
The list went from every row lit up to eleven of twenty-three, which is a
house. This is the same mistake the meter made two days earlier, in the
display layer instead of the enforcement layer, and the same lesson: **a
lease says we offered an address, never that anybody is holding it.**

The cleanup that followed needed `genkan forget`, because there was no way
to remove a device row except a DELETE by hand, and the CLI's role had no
DELETE on `devices` (granted, with the reason: it fails safe, since a
forgotten address leaves `kids_known` and loses the internet rather than
gaining anything). It refuses a named or owned device without `--force`, and
it releases the DHCP reservation, because a pin left behind holds an address
for a device that has gone.

## A reserved address that was not reserved anywhere

**2026-09-04.** `devices.reserved_ip` is the address every control resolves
to: the firewall's `kids_known` set, the block set, the meter, the per-child
filter level and the household IoT policy all reach a person or a rule
through it. Nothing had ever reserved that address at the DHCP server.
AdGuard was holding fourteen dynamic leases and no static ones, so the column
was not a reservation, it was a note of where a device had last been seen. A
device that came back on a different address was blocked, metered and
filtered at the old one until the next scan caught up.

`bin/genkan-adguard-leases`, reachable as `genkan reserve`, makes AdGuard
hand each known device the same address every time. It pins a real,
burned-in MAC and skips a randomised one, because a phone that invents a new
MAC per network would have an address held for a MAC that never comes back,
and it says how many it skipped and why rather than quietly doing less than
asked. It never removes a reservation for a MAC that is not a device we
know: a household may have pinned something by hand and that is theirs.

Two things surfaced while identifying that household's devices, and both
were the same shape: **derived data nobody re-derived.** `genkan-classify`
had `3c:0b:59` as TP-Link when the registry says Tuya, so a bulb was
described to its owner as a TP-Link device. And two MAC prefixes were
claimed by two branches each, where a bash `case` takes the first match, so
`50:14:79` (iRobot) sat under Philips-Hue and a Roomba without a give-away
hostname would have been filed as a light. The table is corrected and
deduplicated, `test/schema-test.sh` refuses a prefix claimed twice, and
`genkan-classify --vendors` re-derives the vendor for every device while
touching nothing a parent decided. The rule the old code got wrong is worth
naming: **never overwriting a parent's choice must not mean never correcting
our own guess.**

## The kids' wifi comes from a router somebody already owns

**2026-09-04.** The access point is the second thing everybody gets wrong
(the first is which cable goes where), and buying one is a cost that stops
people trying Genkan at all. So the guide is written for a specific machine
that is already in thousands of New Zealand drawers, the Huawei HG659 several
ISPs handed out: docs/setup/ap-hg659.md. Seven steps, each with why it
matters, and a closing section that generalises them to any old router.

The load-bearing idea is one sentence: **it is a switch with an aerial, not a
router.** Its DHCP goes off, it gets a static address inside the island, and
the uplink goes into a LAN port. The WAN port stays empty forever, because
anything plugged in there is routed and NATted by that box, which would put a
second router between the children and Genkan and hide every device behind
one address. Naming the symptom ("every device shows as one address") is
worth more than naming the rule.

`genkan ap-check` proves the result from the box and changes nothing. Its
DHCP listen is the segment guard's own filter on purpose, so the two can
never disagree about what is on the wire, with one adaptation: the guard runs
before the island is up, and by the time a parent runs the check our own
AdGuard is serving, so our own address is excluded or it would trip on
itself. It ends by saying what it cannot check, which is the part that keeps
it honest: whether the cable is in a LAN port rather than the WAN port, and
the access point's admin password.

That password is a real limit and the guide says so out loud. A child's
device sits on the same wire as the access point, so its admin page is
reachable without passing through Genkan and nothing here can block it. It is
not a way around the filter, because there is no second path to the internet,
but a child who signs in can change the wifi password or reset the box. A
password that is not the one printed on the label is the whole defence.

## A minute of budget means the device was actually there

**2026-09-02, evening.** A child was cut off as out of time on a day he had
barely touched a device. The meter charged a minute to any child whose device
was "seen" in the last two minutes, and seen meant `last_seen`, which
genkan-devicescan refreshes from the DHCP lease list, and whose own comment
says a lease can never mean here-right-now. A phone in a schoolbag with a
day-old lease burned the whole budget by ten to six. Worse, the way out
looked broken: the parent flipped the internet back on, and the next meter
tick saw no minutes left and cut it again, which read, fairly, as "the
dashboard does not work". The working path (bonus minutes) was not offered
anywhere.

Three changes. genkan-devicescan now also records `active_at`, written only
for neighbours the kernel marks REACHABLE, which means the device answered
on the wire moments ago. The meter spends against that, with a per-device
fallback (presence, then the old lease behaviour) so an older box degrades
rather than silently stopping enforcement. And the Internet chip, when the
reason is out-of-time, says OUT OF TIME and offers minutes instead of a
toggle that loses to the meter a minute later.

A fourth change followed the next morning: the day rolls over at midnight
and the budget comes back, but nothing lifted the block, so a child cut at
23:53 was still cut at breakfast with a full budget showing (only earning
lifted out-of-time). The meter now lifts an out-of-time block, and only
that kind, the moment the child has minutes again, marked set_by='new-day'
and audited. A bedtime or a parent's off is never touched.

That fourth change did not work, and nobody noticed for six days, because
it read the budget through `time_remaining`, which LEFT JOINs `time_ledger`.
A child with no row for today does not read as "unmetered", they read as
**zero minutes left**, which fails the lift's own `remaining_min > 0` test.
And nothing opened tomorrow's row: `ensure_day` is called by bonus, grant,
earn, penalty and spend, and spend is reached only through the meter's
active-kids query, which INNER JOINs the row that does not exist yet and
skips blocked children anyway. So the budget never actually reset. A child
cut at zero on Sunday was still cut on Wednesday, with 90 minutes showing
on the dashboard the whole time, and the only ways out were a parent typing
a command or the child passing a quiz: precisely what the lift was written
to stop being necessary. Found 2026-09-09, on two children at once, one of
them three days cut and the other six.

So the meter now **opens the day before it reads it**: one
`INSERT ... ON CONFLICT DO NOTHING` for every active household child, same
weekend rule as `ensure_day`, before the lift runs. test/meter-test.sh
covers both halves, the lift and the parent's block that must survive it.

The rule behind that one: **a reset that is only ever triggered by the thing
it resets is not a reset.** If the recovery path runs through the state it
is recovering from, it never runs at all, and the dashboard will show the
right number the entire time it is wrong.

The rule: **the thing that charges must read the same evidence as the thing
that answers "are you actually here", and a control that will be undone in
a minute is worse than no control.** An idle-but-connected device still
costs minutes when background traffic keeps it REACHABLE; the honest fix
for that is counter-based activity, and METERING.md carries it as an open
edge, not a solved one.

## The log hides the chatter and collapses the echoes

**2026-09-02.** The first real look at the log was mostly noise: every name
twice (a device asks for the IPv4 answer and the IPv6 one), and pages of
googleapis, samsung cloud, time servers, certificate checks and a password
manager's polling, which say nothing about the person holding the device.
The log and the top sites now hide that chatter by default (a suffix list in
dashboard/analytics-page.mjs, display only, never touching what is blocked,
metered or alerted, and never hiding a name in a metered category), and
consecutive lookups for the same name from the same device within a few
seconds become one row with a count. One tick shows everything again.

The list lives in code for now. If households want to tune it, it becomes
its own category in category_domains and a Settings card. The bigger answer
to "nobody reads a log" is the child page's daily summary, written once a
day by a cheap model from an aggregated brief, which is being built.

## Analytics and logs: the whole log, and every number says what it is

**2026-09-02.** The parent asked for "an analytics page where we can see all
traffic and graphs and what's been viewed", to "go deep into the logs", and to
see time on gaming, TikTok, Instagram and the like, and "attempted porn
sites". The dashboard already had the pieces (Trends, Week, the kid page) but
no way to start from a chart and end at one row. The new page
(dashboard/analytics-page.mjs, /analytics) is that road: lookups over time
per hour or per day stacked by person, blocked lookups by reason, the top
sites per person, the meter's minutes per category, a "worth a look" strip,
and under it the log itself, filterable by person, device, category, allowed
or blocked, reason, site and free text, newest first, with older rows
fetched from /api/analytics without a reload. Click a child, then a site, and
every lookup of it is on the screen.

What it refuses to claim, and why, because "what's been viewed" is not
something a DNS server knows:

- **A lookup is a lookup.** It means a device asked for a name. It is not a
  minute, not a byte, not a page view and not proof a person looked at
  anything: apps ask for names in the background all day, and one embedded
  advert can ask for an adult domain more times than a child ever would. The
  charts and the tiles say "lookups", and the count chart is a new primitive
  (countColumns in charts.mjs) rather than the minutes chart with a different
  title, so no tick or tooltip can ever say "min" over a count.
- **The only minutes are the meter's.** The minutes-per-category chart reads
  category_usage, the same figures as Trends, and says so. On a box where the
  meter has not run it says there are none, and does not offer lookups as a
  stand-in.
- **"Blocked" means unanswered.** Nothing about what would have loaded.
- **The reason is AdGuard's word, stored, not inferred.** dns_log only held
  allowed or blocked, so an advert, an adult site, a child's TikTok being
  switched off and a child sent to the portal because their time ran out were
  indistinguishable. genkan-dnslog now stores AdGuard's `reason` and, for a
  blocklist hit, the name of the list that matched (`filter_list`, read once
  per run from AdGuard's filter status, so the page never has to ask AdGuard
  anything live). "Adult" on the page means the OISD NSFW list matched;
  "gambling" means HaGeZi Gambling did. A household that renamed its lists
  gets "blocked by a blocklist", which is the direction to fail in. Rows from
  before the columns existed show as "reason not recorded" rather than being
  guessed at from the domain.
- **Safe search is not a block.** AdGuard reports a FilteredSafeSearch rewrite
  as filtered, and genkan-dnslog has always stored that as blocked. The page
  labels it "safe search enforced (the site still worked)" rather than
  changing what `action` means under the alerts and the Trends counts.
- **Unattributed stays visible.** Lookups from a device nobody has named are a
  grey band on the chart and a section of their own, never dropped and never
  spread across the children.
- **A VPN, Cloudflare WARP, a browser's own DNS-over-HTTPS or mobile data make
  all of it blind**, and the page says so in the same words as
  docs/tor-and-safety.md. It shows the bypass names Genkan blocked, which is
  the honest extent of what it can do.

Two smaller things came with it. test/alerts-test.sh now feeds one entry
shaped exactly like AdGuard's (UTC, Z suffix, nanoseconds) through
genkan-dnslog itself, from a stand-in AdGuard on a local port, and checks the
stored row is stamped now, with the reason and list kept: the twelve-hour bug
above was invisible to a test that wrote its own rows. And the demo seed's
DNS history was found to be sixteen thousand lookups of one domain from one
tablet, because a lateral subquery that does not reference the outer row is
evaluated once; every pick now does, and the demo shows four weeks with an
evening shape and a few blocked adult and gambling names on a reserved test
domain, because a public seed file is not the place to type real ones.

The rule: **a page that shows a parent "what was viewed" must say, on the
page, that it cannot see that, and must store the reason rather than infer
it.**

## The filter levels are data, and the allow list grows but never narrows

**2026-09-02.** The parent asked for a page "where we can configure what a
young child is versus standard versus teen and what they can and can't do",
and to add sites to the allow list. Three decisions came out of building it.

**A level is a row, and the database wins.** What `young` meant on the DNS
side (parental control, SafeSearch, twelve blocked services) was a Python dict
inside `bin/genkan-adguard-clients`, and that script deliberately never
re-templated an existing AdGuard client, so that a parent who had tuned one
in the AdGuard UI kept the tuning. That was defensible while the levels were
hard-coded and had a quiet cost: moving a child from `young` to `teen` on the
Family page changed their minutes and nothing about their filter, because the
client they already had was never touched. The AdGuard half of each level now
sits on `policies` beside the minutes (`config/db/schema-settings.sql`, filled
once with exactly the dict's values so an upgrade changes nobody's filter),
`genkan tier set` is the one write path, and `genkan-adguard-clients` brings a
drifted client back to its level on every run, the same way the gateway
rebuilds its sets from the database rather than trusting what it finds. Tune
a level on the Settings page, not in the AdGuard UI, where it will not last.
First live run found the `safesearch` column, which nothing had enforced,
disagreeing with the dict for the guest level; the schema sets the column to
what was enforced, once, in the same guarded moment it fills the new columns.
The global blocklists stay global, and the page says why: AdGuard applies a
filter list to every client or to none.

**The allow list can be grown by a parent and narrowed by nobody.** Three
promises live in `always_allow` and the page shows them apart: the safety net
(help lines and schoolwork, `scope='safety'`), the reading list (`learn`,
suffix match), and the search hosts (`category='search'`, exact match, per
"Allowed by address, filtered by name" above). A parent adds to the second and
third through `genkan allow add`, which stamps `added_by='parent'`, and takes
back only what a parent added: a shipped row deleted by hand would return on
the next schema reload, so refusing with that reason is more honest than a
removal that lasts until the next upgrade. The safety rows are refused by a
trigger in the database, `always_allow_keep_safety`, which refuses DELETE and
any UPDATE that narrows the scope, for every role including the superuser.
`kids_agent` was granted DELETE on the table for the reading list, and the
trigger is what keeps that grant from ever reaching 1737. Both are proved in
`test/db-role-test.sh`. The page also says, next to the Add button, what
adding a domain means: the firewall allows by address, and addresses are
shared, so the neighbours come too; only the name layer is exact.

**The switches that are off stay off.** Device claiming, the household IoT
policy's enforcement and the house board each get a control on the page with
the honest sentence beside it, and their defaults are untouched: `off`,
`observe` with the timer left disabled, and `false`. Anything that lives in a
file rather than the database (the portal's flag window, the timezone, the
whole-house cut's length) is shown read-only with where it lives, rather than
given a box that would save nothing. The card at the bottom, "What this page
cannot do", is there for the same reason every limits section in this repo is:
a settings page that implies a per-device blocklist, an HTTPS portal or sight
through a VPN would be lying, and the credibility of the rest rests on not
lying there.

## Learning is the other half of the product, and the tutor stays in the house (2026-09-02)

The ask, in the owner's words: think about how we can create a really good
e-learning area, because that is going to be just as big a selling point as
the filter, especially once AI agents really understand the kid and help
train and tutor them. Community-driven, anyone can add to it, out to schools,
schools' notes for each year loaded in as study notes. All free; parents pay
only for AI tokens, their own key or ours at a small markup that covers
development. The key thing: the data and everything is in control in their
house, and the tutors call out to Anthropic or other models to provide
world-class tutoring.

**Decision: learning is the other half of the product, built in the open,
and the tutor runs in the house with the smallest possible thing leaving
it.** The design is `docs/LEARNING.md`; this entry is the why.

### Why learning is the other half and not a feature

Every screen-time product ends at the same place: the clock runs out and the
argument starts. Learn-to-earn was the way out of that, and the moment the
banks passed forty it stopped being a doorway and started being somewhere a
child spends real time. "A curriculum, not a demo" recorded that. The next
honest observation is that a child who spends real time somewhere deserves a
place built for it, not a shelf of cards sorted by age. That is the Learning
home, and it is being built as this entry is written.

The filter is the reason a family installs Genkan. The learning is the reason
they keep it, and it is the part a school or a teacher can contribute to
without knowing what nftables is. Those two audiences are different, which is
also why content review and firewall review are already separate queues in
the registry design.

### Why the tutor stays in the house, and what that means exactly

The obvious build is a tutoring service: the child's history goes to a
server, the server talks to a model, the family gets a tutor that knows the
child. It is the one thing this project cannot build, for the reason recorded
under "Content lives in a registry": a server we run that every house talks to
is the first thing in Genkan that watches households. A tutoring server would
be worse than a registry server, because what it would hold is not which
packages a house asked for but what each child does not understand.

So the shape is fixed by the constraint rather than by convenience:

- **The tutor process runs on the box**, on the parent's side, next to the
  dashboard, never inside the island. It is the one place in Genkan that may
  open a connection to a model, so "what can reach a model" is one process
  with one configured destination and a test can prove the island cannot.
- **The child's work never leaves.** Quiz history, what they read, what they
  keep getting wrong, the tutor's own notes about how they learn: all in the
  household database and nowhere else. The runbook already held this line
  (`docs/runbooks/ai-tutor.md`); the built-in tutor inherits it.
- **What leaves is one exchange**: the question at hand, the minimum context
  for a lesson, to one model the parent chose with the parent's own key.
  `docs/LEARNING.md` writes the may-send and never-send lists as lists,
  because a list can be checked and a paragraph cannot. The DNS log, the
  device list, the time ledger and anything about another child are on the
  never side by any setting.
- **The parent sees the request, not a summary of it.** Every request is
  stored on the box before it goes, and a "show me first" mode holds each
  one for the parent to read and send by hand. That mode is also how a
  reviewer checks the lists are true.
- **Off by default, behind a rules page, per child**, and off again after an
  upgrade until a parent says otherwise. A child cannot switch it on.
- **A local model is a first-class choice**, and with it nothing leaves at
  all. It is a weaker tutor and the page says so.
- **The tutor has no power.** It never marks, never credits, never blocks. A
  tutor a child trusts must have no ability to punish, which the runbook
  said first and which becomes structural: it has no write path to the
  ledger and is never wired into enforcement.

### Why bring-your-own-key comes first, and what "not about money" has to mean

The owner's position is that the platform is free and parents pay only for
tokens, their own or ours at a small markup. The order matters. BYO key
first, because it is the version where Genkan sees no key, no account and no
bill, and where the honest answer to "how do I know you are not monetising my
kids" stays "read the code". A local model second, because it is the version
where nothing leaves. A hosted token option last and maybe never, and only
on terms the charter states in public: a published price and margin, compute
and not data, never required.

That last one cannot be built quietly. The charter's P10 says there is
nothing to buy, and the roadmap says the same. Both would have to be
rewritten in the open, on their own, before any token is sold, and
`docs/LEARNING.md` section 6 proposes the wording so the decision is a
decision rather than a drift. Commercial thinking about the token option and
the schools channel lives in the private repository, as everything commercial
does, and nothing from it lands here.

### Why a school is a source and never a recipient

A school's notes are the most useful content a family could install, and a
school is also exactly the kind of "concerned adult" recipient P6 was written
to refuse. The design holds both: the school hands over text, names a teacher
who reads the finished package and signs it, and gets its name on it and
nothing back. Not a completion report, not a class view, not an install
count. The registry has no counts and recommends against building them. The
draft newsletter paragraph in `docs/LEARNING.md` says so to parents in the
school's own voice, and it is written now so the promise is on the page
before any school is asked to make it.

### Why social is later, and what "later" is allowed to look like

The house board is not a leaderboard, for reasons `docs/GAMIFICATION.md`
records, and a board between houses inherits every one of them with an
audience. Anything social is opt-in per child and per friend, house to house
over the households' own connections, never through a server we run, and
carries the board's rules whole: no ranks, no totals, no streaks, no last
place. Nothing is designed, because there is not yet a Learning home to be
social about.

### What this entry does not decide

Whether the charter changes proposed in `docs/LEARNING.md` are adopted as
written; whether a hosted token option is ever offered; which three providers
ship first (the page names Anthropic, OpenAI and Google as the intended set);
what the shipped retention for tutor sessions is (the page says weeks, not
years, and leaves the number); and whether a `notes` package kind or an
extended read-first page is the right home for a school's notes. Each is the
owner's call, and the page marks every one of them as not built.

Nothing in this entry is built. The Learning home and the AI child summary
are in progress on other branches. Everything else on `docs/LEARNING.md` is a
design, and the table at the end of that page says so line by line.

## The Learning home: a year, a curriculum, and what is next (2026-09-02)

The public demo showed one child, and a flat list of forty banks sorted by
age. A parent looking at it saw a quiz app with a long menu. The owner's
words: "it needs a dropdown for what year their kids are in and then actually
show the study for that in the curriculum, so that a parent goes, oh, this is
actually an e-learning tool as well."

**Every bank now says where it sits.** `subject` (one of the eight NZ learning
areas, or `general`, or `other-countries`), `year_from` and `year_to` (NZ
school years, 1 to 13), and a `year_note` saying how that was chosen. The
band was chosen by reading each bank against `research/curriculum-nz.md`,
not by a formula: a bank titled "Years 7 and 8" is a match, a bank written
"for ages 12 to 15" is age minus four and the note says so, and chess is
"not on any curriculum, playable from about Year 4" with a band wide enough
to be honest. `tools/validate-quizzes.mjs` checks the values when they are
present and only warns when they are absent, because a bank written on the
dashboard has none and must keep playing.

**A page per year, not a filter on the hub.** `/learn` lays the shelf out as
a school year: the curriculum level that year is, the subjects with the banks
that fit, and for each bank what this child has done (passed, best score,
last round, read up). One "next up", chosen by a rule a child can understand:
the bank whose last round was a fail, then a subject they have not opened,
then the one they passed longest ago. The hub stays a flat list sorted by
age. A child who has just run out of time wants the quickest route to
minutes; the Learning home is for the other mood, and the time's-up page
links to it. Nothing is locked: the year decides what sits at the top, and
"other years" and "other countries" are one tap down.

**The child's year comes from what a household already fills in.** There is
no year column and this change adds none. A note on the child that says
"Year 7" wins; otherwise age minus four, and the page says which it used.
The chooser overrides it for a look at another year, and says so rather than
pretending the child moved school.

**The demo gets a switcher; a home does not.** Under the demo banner, a row
of the invented children and their years, and a visitor with no `?kid=` is
sent to the child who is out of time, because that was the screen the demo
existed to show and it was showing "device not recognised" instead. All of it
renders only under `GENKAN_DEMO`. At home the child is whoever the device
belongs to, and a page that let a child tap a sibling's name would let them
read that sibling's minutes, which is exactly what `whoIs()` refuses.

**The result page teaches.** The explanations have been in every bank since
the start and a child only ever saw the study page's copy of them. Now every
missed question comes back on the result page with what they said, the
answer and why; a line says exactly what was earned and why, or why not
(the pass mark, the cooldown, the cap, in numbers); and "try the ones you
missed" runs a practice round of just those. **Practice earns nothing, on
purpose.** No minutes, no cooldown, and no row in `quiz_rounds`, because a
practice set is the hard questions by construction and logging it would
push the ramp towards "building" for a child who chose to redo them. The
economics in LEARN-TO-EARN.md are untouched.

Two things found on the way. `awardBadges` was being called with a bank id
where it wanted the bank, and with no score, so no badge except "put in the
hours" had ever been awarded from the portal; fixed. And the portal greeted
a child with "your time, your call" over a clock at zero when the gateway
had not yet written the block (the demo has no gateway; at home it is a
fifteen second window). A zero is time's up whatever `category_state` says.

Not built, and said on the page: study notes and tutoring. One sentence,
that they are coming and that everything will stay in the house.

## Storage a parent can see, retention a parent can set

**2026-09-02.** The parent asked for "database pruning tools in the settings
or system page where parents can see how big their database is and how much
space is left on disk", with buttons for 30, 60, "whatever days, with
dropdowns, but they can type in any number as well", and the observation
that "as months and years go by, the logs will get stupidly big". The nightly
pruner and the `retention` table already existed (PRIVACY-CHARTER.md named
the gap and the pruner closed it); what did not exist was any way for a
parent to see what it holds or to change a rule without SQL. Four decisions.

**The page reads a view; only the owner deletes.** Sizes need no special
rights (`pg_database_size` wants CONNECT, `pg_total_relation_size` works for
any role that can see the table), so the Storage card reads a
`storage_status` view in `schema-retention.sql`: each rule's size, the
planner's row estimate, and its oldest row. It says "about 67,000 rows"
because `n_live_tup` is an estimate and a `count(*)` over a year of
`dns_log` is not something a settings page should do on every load. The
deleting stayed exactly where it was: `bin/genkan-prune`, as the database
owner. `kids_agent` was given UPDATE on `retention.keep_days` for `genkan
retention set` and nothing else, not INSERT or DELETE on `retention` (a
table without a rule is never pruned, and inventing or removing a rule is
owner work) and still no DELETE on `dns_log`. The Settings page's prune
buttons therefore run `genkan prune`, which runs the pruner, which gates
every argument a second time because a script on the superuser path must
not trust that it was called by `genkan`. `test/db-role-test.sh` proves the
fence and the gates; `test/schema-test.sh` runs the pruner end to end on its
throwaway.

**Delete and audit in one statement.** The dashboard gives a command eight
seconds; a year of lookups on a small box, then a vacuum, can take longer.
So each deletion is one statement that deletes and writes the
`block_events` row (`prune:<table>`, `deleted:<n>`, the reason) together,
and `genkan prune now|dns-log` runs the pruner detached, waits six seconds,
and if it is still going says so and points at the block log, rather than
being killed mid-sentence. A run nobody watched still recorded what it did,
and a run that was watched cannot have deleted without recording it.

**The one-off does not touch the rule.** "Delete lookups older than 7 days"
today and "keep 30 days" as the rule are different wishes, and a household
has both at once. `genkan prune dns-log <days>` deletes and leaves
`retention` alone; the row it writes says so. The dropdown is presets and
the box beside it takes any number inside the table's own CHECK (1 to
3650), and Save reads the box, so what is typed is what is sent.

**The card says what a prune cannot do.** Postgres keeps freed pages for new
rows and shrinks a file only when the empty pages sit at its end, so after
most prunes the size on the card does not fall, it stops rising. The pruner
runs `VACUUM (ANALYZE)` and reports the size before and after honestly
rather than claiming space it did not free; `VACUUM FULL` locks the table
and is a line in docs/OPERATIONS.md, not a button. A deleted row is gone,
Genkan makes no backup of its own, and the backup line in OPERATIONS.md is
the parent's to run. The demo shows the card with its own database's true
figures and its buttons answer with the demo line, as every control there
does. The charter's own words sit on the `dns_log` row: a family does not
need a permanent archive of its children's browsing, and a longer window has
to justify itself on its own terms, not on the charts looking better.

## The child page: insights in the house, a summary by an AI only when asked, and what leaves (2026-09-02)

The ask was an AI summary per child: click a name, get what they did today
and this week, charts, trends, suggested rewards, and advice a parent can act
on ("on the computer they are learning; on the phone, there are the things
to talk about"). The first design decision was that almost none of that
needs an AI, and the part that does must not be allowed to change what the
project is.

**The insights are computed in the house, with no AI, and they are the
page.** `dashboard/kid-insights.mjs` turns the tables into today and the last
seven days against the seven before: minutes from the meter (the only honest
minutes, and "no minutes recorded" when it has none), minutes earned by
quizzes and chores, rounds passed, study-page visits, lookups per kind and
per device labelled as lookups, blocked counts by kind, whether bedtime ran
and whether the phone was awake inside it, and which device is used for what.
From that a rule-based "what changed" list, where every line says what it
measured, and a short list of suggested rewards priced in the household's
own learn-to-earn rate (a pass pays `default_minutes_per_pass`, so a bonus is
two or three passes' worth), each with the exact command and its exact effect
shown before the button does anything. Every write goes through `genkan
bonus`, `genkan grant` or the existing bedtime extension. Nothing new can
change a block. A badge is not a reward a parent can give, so it is not on
the list (docs/GAMIFICATION.md). With the AI card off, which is how it ships,
this is the whole page, and it is not a lesser version of anything.

**The AI narrative is opt-in, small, once a day, and honest about what
leaves.** PRIVACY-CHARTER.md P1 had one outbound request (the Tor relay
list) and a plain sentence that a second would be a finding. This adds a
second, and the charter is edited in the same change, in full: a parent turns
the card on (a button that says what leaves), puts a key in the gitignored
`secrets.env`, and enables `kids-summary.timer` by hand. Then
`bin/genkan-kid-summary` sends one compact brief per child for yesterday to
Anthropic's API each morning, stores the note that comes back, and on a
Monday writes the week from the seven daily notes rather than from the data
again. The brief is built by the same function the page uses to show "What
would leave the house", so the JSON a parent reads is the JSON that goes,
and the JSON that went is stored beside every note. It carries counts, an
age, a filter level, device kinds and up to three top domains per kind. It
does not carry a name (the model writes "the child" and the page puts the
name back), a label, an address, a timestamp finer than a date, or any log
row. It is kept under about 1,500 tokens, the model is a setting with the
cheapest one as the default, and the page says what a note costs in cents,
estimated before and actual after. The public demo refuses to send.

**Why once a day and not on every page view.** A summary re-generated per
view would be a running cost, a running leak, and a page that says something
different each time it is opened. One row per child per day, written once
and read many times, is cheaper, quieter, and gives a parent a stable thing
to refer back to. The two on-demand buttons ("today so far", "this week so
far") exist because Tim asked for them, and they write rows the worker later
replaces with the finished day or week.

**Why not a local model by default.** A model on the box (Ollama and a small
instruct model) would keep even the brief in the house and would make the
card safe to ship on. It is the better default and it is not built: the
household boxes this runs on are small, a note that takes ten minutes to
write is a note nobody waits for, and the quality gap for a warm, careful
piece of prose is real today. Recorded here as the roadmap item it is: when
a local model writes a decent note in under a minute on the kind of box
Genkan runs on, it becomes the default and the API becomes the option.

**What was deliberately left out.** No summary for a guest child (P12). No
summary sent anywhere but the page (P6). No automatic reward: the model may
say a reward is deserved, the button is still the parent's. No "advice" that
diagnoses: the prompt forbids labels, moralising and health advice, and asks
for questions to raise rather than conclusions to draw. And no attempt to
measure minutes of learning: the gateway cannot see how long a child spent
reading, so the page counts minutes earned by learning and lookups to
learning sites, and says which is which.

## Idle is not screen time

**2026-09-24.** A child had no internet by 11:31 with 180 minutes charged, and
had barely used the iPad. The whole-internet meter charged a minute whenever a
device answered on the wifi (kernel REACHABLE). An idle iPad answers all day.
The category counters for the same morning showed 32 minutes of Roblox and no
video.

The 2026-09-02 entry above named this edge and left it open. It is closed now:
kids.nft counts every byte per device in `any_dev` (content delivery excluded),
genkan-meter reads and resets it each minute, and only a device over 500 KB in
that minute is charged. The line comes from measuring the live island, not
from a guess: idle devices moved up to about 100 KB a minute, play moved
megabytes.

The same afternoon turned up 16,359 copies of genkan-catmeter's download
counting rule in the live metering chain. It checked for its rule with
`nft list chain | grep -q` under pipefail, so every match read as a miss and
the rule was added again, once a minute, since the download category shipped.
Every packet off the island walked all of them. tools/lint-pipefail-grep.py
did not catch it because the producer was a shell function (`nftx`), not a
bare command. Both checks now read the chain into a variable first.

The rule: **charge for what a child did, not for where their device was.**

## An extension ends when it says it ends

**2026-10-03.** `genkan schedule extend` was unsafe to offer a parent from the
day it shipped. Thirty minutes granted at 20:38 on 2026-09-23 left the child
online until morning, and the meter charged the next day's budget overnight.

The worker's release step exists so a parent's own "on" during a bedtime holds
until morning instead of being stamped back a minute later. It recognised a
release as "a window we asserted, now unblocked". An extension produced exactly
that shape: it moved the window's start, the worker lifted its own block, and
when the extension ran out the window was back with the category unblocked.

The test is now who unblocked it. A category the worker lifted carries
`set_by='schedule-lifted'`, and that is never a release. A parent's "on" writes
`set_by='agent'` and still is. No schema change was needed: the evidence was
already in the row.

The rule: **a safety rule that protects a parent's decision must check that
the decision was a parent's.**

## A social limit nothing could reach (PROPOSED, 2026-10-03)

**Status: proposed. Needs Tim.** Not in force until branch
`social-minutes-count` is merged and installed.

METERING.md said social is "blockable, but not counted". The Family page
offers a social limit anyway, and its hint says that when a limit is reached
"that one thing is blocked for the rest of the day". Both cannot be true, and on
the live box the page is the one that is wrong: `category_usage` has never held
a single social row, so a 15 minute social limit set for a child has never
fired once.

Two honest answers were open:

1. **Count social.** Its minutes come from the per-service meter, which already
   measures Instagram, Snapchat, Facebook, X, Reddit, Discord and Pinterest one
   by one: a child active on any of them in a minute earns one social minute.
   The catmeter enforces it like gaming and video. Built and tested on the
   branch.
2. **Stop offering it.** Take the social box off the Family page and say
   "blockable, not limited", which is what the system actually does today.

Proposed: **1**. A parent who typed 15 into that box meant it, and the
measurement already exists. The cost is that a child who was never limited
will start being limited, which is why it waits for a parent's yes rather than
shipping overnight.

The rule, either way: **a box on the page is a promise. If nothing can keep it,
the box goes.**

## Dinner is a clock, not a block on anybody (PROPOSED, 2026-10-03)

**Status: proposed, on branch `dinner-ends-itself`. Needs Tim**, because it
changes what the dinner button does.

`genkan dinner` wrote a parent's block onto every child, and `resume` wrote a
parent's "on" over all of them. Three things followed. It never ended unless
somebody remembered: a pause pressed at 13:38 on 2026-09-27 was still on at
19:45, and one pressed at 20:47 on 09-30 outlived a resume tap that never
landed. Pressed during a bedtime, it relabelled the bedtime as a parent's
block, which the morning lift skips. And `resume` switched a child on in the
middle of their bedtime.

The whole-house cut already had the answer (DECISIONS, the house cut, and
schema-shared.sql section 4): one timestamp, read by `blocked_device_ips`,
nothing written against anybody. Dinner now works the same way, defaults to
an hour, is capped at four, and the portal tells a child "Family time, back at
7:40". The portal now says the same for the whole-house cut, which it never
mentioned before.

The rule, again: **a cut you have to undo by hand is a cut that outlives its
reason.**

## How many PIN guesses, and counted against what (PROPOSED, 2026-10-18)

**Status: proposed. Needs Tim.** Nothing here is built. The choice was left
open by the 2026-10-15 security review (research/security-review-2026-10-15.md,
"Open, and needing a decision").

There are two PINs, and both are guessed the same way. The **sign-in PIN**
(`children.portal_pin`, `genkan pin set`) lets a child see their own page from
a device that is not theirs. The **claim PIN** (`children.claim_pin`, device
claiming, off by default) binds a new device to a child at once, at that
child's filter level and on that child's clock, with no parent's yes. Both are
four to eight digits, and `genkan pin set` refuses the fifteen everybody tries
first.

**What the limit is today.** Ten wrong PINs from one address in any fifteen
minutes, then that address waits (portal-me.mjs `MAX_FAILS`,
`FAIL_WINDOW_MIN`; the claim page has the same rule in portal.mjs). An address
is whatever the device was given by DHCP, and the pool is 100 addresses
(`.100` to `.199`) on 24 hour leases. So:

- **From one address**, without any trick, ten every fifteen minutes is forty
  an hour, about 960 a day. A four digit PIN (9,985 to try) falls in at most
  about ten days of steady guessing, five on average. Nobody notices: wrong
  tries are written to `portal_pin_attempts` and `device_claims`, `genkan pin
  status` counts the last hour, and nothing raises an alert.
- **With a changing MAC address**, which a laptop does in one command and a
  phone does with its "private address" switch, each new MAC is a new lease
  and a new address with ten fresh tries. Up to 100 addresses a day at forty
  an hour each is 4,000 an hour: a four digit PIN in under three hours.

What a correct guess wins differs by PIN. A sign-in shows the sibling's page:
their minutes, their history, their goals. It cannot earn: the portal counts
a PIN session as the child's own only on the child's own device (portal.mjs,
where the session is marked `real`), and every earning POST needs that.
(`portal_settings.pin_may_earn` is the switch that loosens this. Until
2026-10-20 nothing read it; it now works, off by default, set with `genkan pin
earn on|off`. The counts below assume it is off.) A claim PIN is the bigger prize:
a younger child can claim a fresh device as their older sibling and get the
older sibling's filter level and allowance on it, straight away.

**The options.**

1. **Per address, as now.** A sibling cannot lock you out, because their
   wrong guesses count against their address, not your name. The cost is the
   arithmetic above.
2. **Per child.** Ten wrong PINs against one child's name in fifteen minutes,
   from anywhere, and that name waits. MAC cycling buys nothing: a four digit
   PIN takes about five days on average whatever the guesser does. The cost:
   a sibling can lock you out on purpose, all day, ten taps every quarter of
   an hour. What that costs the child locked out is smaller than it sounds,
   because a child's own device needs no PIN at all (the portal knows it by
   its address). They lose signing in from somebody else's device, and a
   parent's `genkan pin unlock` gives it back.
3. **Both, with a parent told.** Keep the per address limit as it is. Add a
   per child ceiling of 30 wrong PINs a day, and raise one `warn` alert, to
   the household's routes, at the 10th wrong PIN against one child in a day:
   "Somebody has been guessing a PIN on the kids' portal." (`name_ok` false:
   the dashboard says whose.) A child who wants to lock a sibling out can
   still do it, but not quietly: the parent hears about it before the lock
   lands. A guesser gets 30 tries a day however many addresses they hold, so
   a four digit PIN takes about five months on average, and the first day of
   trying is a conversation.

**Proposed: 3.** The decision that matters is not the number, it is that
guessing should be seen. Every option above can be beaten by a patient child;
only the alert changes the answer from "they got in" to "we talked about it".
The lock-out-a-sibling move becomes a thing a parent finds out about the same
evening, which is a deterrent on its own, and it never touches the sibling's
own device.

Two smaller changes go with it, both cheap: the claim PIN gets the same per
child ceiling and alert, since it is the PIN worth more; and `genkan pin set`
suggests six digits (still accepting four), because each extra digit
multiplies every number above by ten.

**Migration.** None for the data. `portal_pin_attempts` already records the
child's name beside the address; `device_claims` already records the child.
The new rule is a second count over rows that already exist, and an alert row
written by the portal: neither portal role may INSERT into `alerts` today
(`kids_app` has SELECT and UPDATE, for the dashboard), so `kids_portal` needs
INSERT on `alerts` and its sequence, and nothing more. Wording goes in `notify_wording`
(`pin-guessing`, `name_ok` false, `detail_ok` false). `genkan pin unlock`
clears both counts, as it clears the one today.

**Tests needed** (test/portal-test.sh already sends from several source
addresses with `curl --interface 127.0.0.x`, which is what these need):

- ten wrong PINs from one address still lock that address and no other;
- 30 wrong PINs against one child, spread over six addresses, lock that child's
  name and no other child's, and the right PIN then waits too;
- the 10th wrong PIN against a child in a day raises exactly one alert, the
  11th to the 30th raise none, and the alert names no child on a lock screen;
- a locked-out child's own device still opens their page without a PIN;
- `genkan pin unlock` clears both the address and the child counts;
- the claim page: the same three checks against `claim_pin`;
- parallel guesses still cannot overrun either count (the per address queue
  in portal-me.mjs handles one address; the per child count needs the same
  read-and-write under one lock, or the race portal-me.mjs describes, "14 of
  30 checked against a limit of 10", comes back across addresses).

## A PIN digest a child cannot simply run through (PROPOSED, 2026-10-18)

**Status: proposed. Needs Tim.** Nothing here is built. Left open by the same
2026-10-15 review.

**Today** both PINs are stored as `salt:sha256(salt:pin)`, a 12 byte random
salt and one round of SHA-256 (bin/genkan `pin set`; the portal checks with
`pinMatches` in portal-me.mjs and portal.mjs). One round is fast on purpose
and wrong for a password store: anybody holding the digest tries every four
digit PIN in about 40 milliseconds and all 10^8 eight digit ones in about six
and a half minutes, on one core of this box in plain Node (measured
2026-10-18, 3.9 microseconds a try), and far faster on a graphics card. The
salt only stops one table serving every household.

**Who can hold the digest.** Nobody a child should be. The digests sit in
`children`, which the portal's role and the dashboard's role can read and a
device on the island cannot reach. The copies are the database backups and
the upgrade snapshots under `/var/lib/genkan`, which are root's. So the digest
is the second lock, and docs/KIDS-PORTAL.md says plainly that the first lock
is the database being out of reach. The question is what happens the day the
first lock fails: a portal bug that lets a request read rows, a backup left
somewhere readable, a laptop that once ran `pg_dump`.

**The options.**

1. **Keep it.** Honest about what it is, and documented as such. A child who
   gets the digest has every PIN in the house in a second.
2. **scrypt, every PIN set again.** Clean, and it means every parent re-runs
   `genkan pin set` for every child, and every child learns a PIN twice. A
   household that never reads the release notes keeps the fast digest, so in
   practice it does not happen.
3. **scrypt, rehashed on the next successful sign-in.** New PINs are written
   as scrypt. An old-style digest still works: when a child signs in with the
   right PIN, the portal, which has the PIN in hand at that moment, writes the
   scrypt digest in its place. Nobody sets anything again.

**Proposed: 3, with one honest limit stated beside it.** A slow hash cannot
make a short PIN strong. At scrypt N=2^14, r=8, p=1 (40.8 ms and 16 MB a try
on this box, measured 2026-10-18) a stolen four digit PIN still falls in about
seven minutes of one core, a six digit one in about eleven hours, an eight
digit one in about seven weeks; a laptop's eight cores divide each by eight.
Against a child with a copy of the database the change turns "every PIN, at
once" into "hours to days for six digits or more", and it is worth having for
that, but the PIN length is the bigger lever (which is why the entry above
suggests six digits).

**What a child could do under each.** Under 1, with the digest: every PIN, at
once, then sign in or claim as anybody. Under 2 or 3: the same eventually for
a four digit PIN, much slower for six or more, and nothing at all without the
digest, which is unchanged. Under 3 there is one thing more to get right: the
rehash is a write to `children`, and the portal's role cannot write to
`children` today (test/demo-test.sh checks it cannot edit the family). That
stays true. The write goes through one database function instead:

    pin_upgrade(child_id int, which text, pin text, new_digest text) RETURNS boolean

`SECURITY DEFINER`, owned by the database owner, `search_path` pinned, and
`EXECUTE` granted to `kids_portal` alone. It replaces the digest only when the
stored one is the old format AND `sha256(salt || ':' || pin)` (core SQL since
PostgreSQL 11) matches it AND `new_digest` is a well-formed scrypt string. So
a portal that has been subverted can only upgrade a PIN it already knows,
which gains it nothing it did not have.

**The format.** `scrypt$16384$8$1$<salt hex>$<digest hex>`, the parameters in
the string so they can be raised later without guessing which rows are which,
and the old `salt:hex` still recognised by having no `$`. The portal hashes
with Node's asynchronous `crypto.scrypt`, never `scryptSync`: the async one
runs on libuv's pool of four threads, so a burst of guesses from many
addresses costs at most four at once (64 MB), not one per request, and never
stalls the event loop that serves every other child. `genkan pin set` hashes
with Python's `hashlib.scrypt`, the PIN passed on stdin and never on a command
line, where `ps` would show it.

**Migration.**

1. Ship the function, the new format in `pinMatches` (both formats accepted),
   and `genkan pin set` writing scrypt. Load order: the function goes in a new
   schema file after schema-claim.sql; grants.sql grants EXECUTE.
2. On each successful sign-in or claim with an old digest, call `pin_upgrade`.
   If it fails, the sign-in still succeeds: the upgrade is a courtesy, never a
   gate.
3. The limit of 3: a PIN nobody uses is never upgraded, and most children use
   their own device and never sign in. So `genkan pin status` says which
   children still have the old digest, and the dashboard's Family page shows
   it, with "set a new PIN" beside it. After a release or two the old format
   can be refused outright, which is the one step that would make a parent
   set a PIN again, and only for a child who has not signed in since.

**Tests needed.**

- the same PIN and salt give the same scrypt digest from `genkan pin set`
  (Python) and from the portal (Node): one fixed test vector checked by both,
  or the two halves will drift and every new PIN will fail;
- an old-style digest signs in, is replaced by a scrypt one in the same
  request, and signs in again under the new one;
- a wrong PIN against an old digest changes nothing;
- two sign-ins at once with an old digest upgrade it once and both succeed;
- `pin_upgrade` refuses a wrong PIN, a malformed digest and a row that is
  already scrypt, and `kids_portal` still cannot `UPDATE children` directly
  (test/db-role-test.sh);
- `genkan pin set` never puts the PIN on a command line: run it with a
  stand-in `python3` first on PATH that records its own arguments and then
  hands over to the real one, and check the PIN is not among them;
- a burst of 40 wrong PINs from ten addresses leaves the portal answering
  other children within a second, which is the event loop staying free.

The rule, whichever is chosen: **the digest is the second lock. Say which one
is the first, and say how long the second one holds.**

## A child can ring a parent's phone through do-not-disturb (PROPOSED, 2026-10-20)

**Status: proposed. Needs Tim.** Nothing here is built. Left open by the
security review's second round (docs/SECURITY-REVIEW-2026-10.md, "Open, needs
Tim", item 3).

**What is true today.** `bin/genkan-segwatch` listens on the kids' wire for
eight seconds every ten minutes. Anything that looks like a DHCP server (UDP
from port 67, not from the gateway's own address and card) or a foreign DNS
server raises an `urgent` alert in category `segment`, at most one an hour.
`genkan-notify` (every two minutes) sends `segment` at **ntfy priority 5**, the
level a phone shows in do-not-disturb, and urgent alerts go through a route's
quiet hours unless the household turned that off (`quiet_urgent`). Three
categories are priority 5: `self-harm`, `segment` and `watch`.

**What a child can do.** Any laptop on the kids' wifi can send a DHCP-shaped
packet: one line of Python, a phone app, or `dnsmasq` left running. That is a
priority 5 buzz on every parent's phone within about twelve minutes, then one
an hour for as long as the laptop keeps it up: through quiet hours, through
do-not-disturb, all night. The alert names the address the packet came from,
but that is the IP address in the packet, which the sender chooses; it does
not reliably say which device did it.

The real event it exists for is serious. On 2026-09-18 a second access point
bridged the kids' wire to the house network at about 03:20; two DHCP servers
fought over both networks, and nobody knew until the business network broke
at 07:30.

**The options, and what a parent loses under each.**

1. **Keep priority 5.** A real bridge at 3am wakes a parent at once. The cost:
   a child who wants to can wake both parents every hour, and the only levers a
   parent has to stop it are muting the Genkan app, turning off urgent alerts
   in quiet hours, or removing the route. **Every one of those also silences
   the self-harm alert**, which is the one message the notification design is
   bent around. A parent driven to that at 3am has traded the care alert for a
   night's sleep, and will not remember to undo it.
2. **Drop `segment` to priority 4.** Still urgent, still through Genkan's quiet
   hours, still once an hour, but it respects the phone's own do-not-disturb.
   Daytime is unchanged: it buzzes. What a parent loses: a real bridge in the
   night is read when they wake, not when it starts. For the 2026-09-18 night
   that is about 07:00 instead of 03:30, still before the business network
   broke. It is not free: while two routers share the wire, a child's device
   can take a lease from the house router instead of Genkan's, and on that
   lease it has no filter, no budget and no bedtime. Under option 2 a child
   awake at 4am with such a lease is unseen until the parent wakes. (The
   `house-lan` warning, below, may catch the device, at priority 4 as well.)
3. **Hold `segment` in a route's quiet hours.** Urgent everywhere else, but
   inside the quiet hours a parent set on the route it waits, like an ordinary
   alert, and goes out as one message when they end. What a parent loses: the
   same night-time delay as option 2, but only inside quiet hours they chose,
   and only on routes that have quiet hours at all; a route without them keeps
   ringing at 5 through do-not-disturb. It also needs code: quiet hours today
   are decided by severity, so this needs a per-category exception
   (`notify_wording.quiet_hold`) that `genkan-notify` reads.

**Proposed: 2**, knowing the cost above. It is the smallest change that
removes the abuse: one row of data, no new rule in the notifier. It hands "wake me or not" to the setting the
parent already uses to say "do not wake me", the phone's own do-not-disturb,
rather than to a second set of hours inside Genkan. And it leaves `self-harm`
as the only priority 5 a child can reach from the wire, so no parent is pushed
into silencing it. Option 3 is a reasonable addition later if a household
without do-not-disturb asks for it.

**What goes with it, whichever is chosen.**

- The alert should say which device sent the packet as far as anything can:
  run the listen with `tcpdump -e`, so the line carries the sender's hardware
  address, and let the dashboard match that to a device. Both the IP and the
  hardware address can be forged, so the dashboard says "sent as", never "sent
  by". The lock screen gets neither: `segment`'s words do not change.
- `watch` (also priority 5) can be raised by a child too, by pulling the kids
  access point's cable, but only once per problem and then at most daily. That
  is not the same abuse and is left as it is; it is noted here so nobody has to
  rediscover it.

**The lock screen.** Unchanged words, per docs/NOTIFICATIONS.md (no child's
name, `name_ok` false):

> **Genkan: another router is on the kids wifi**
>
> Genkan heard a second DHCP or DNS server on the kids network. That is nearly
> always an access point bridged to the house network, and it can break both
> networks. The detail is on the dashboard at home.

Under option 3 the morning message uses the existing `body_many` ("Genkan
keeps hearing..."), which already reads correctly for a night's worth.

**Migration.** `notify_wording` is seeded with `ON CONFLICT (category) DO
NOTHING`, so changing the seed alone reaches new installs only. A household
that has loaded it needs `UPDATE notify_wording SET priority=4 WHERE
category='segment' AND priority=5` in schema-notify.sql. That moves a household
still on the shipped value and leaves one that chose its own.

**Checks needed.**

- test/notify-test.sh, with its stand-in ntfy server: a `segment` alert goes
  out with priority 4; a `self-harm` alert still goes out with 5;
- the set of priority 5 categories after a fresh load is exactly `self-harm`
  and `watch`, so a later seed row cannot quietly add one;
- test/schema-test.sh: a reload over a household with `segment` at 5 moves it
  to 4, and over a household that set it to 3 leaves 3;
- under option 3 only: a `segment` alert inside quiet hours is held while a
  `self-harm` alert in the same run is sent, and the held one goes out once
  when the hours end;
- test/container-test.sh: the `segment` alert's detail carries the sender's
  hardware address (with `-e`), and the forged-gateway-address check still
  raises it.

## A packet at start-up can keep the kids' network off (PROPOSED, 2026-10-20)

**Status: proposed. Needs Tim.** Nothing here is built. Left open by the
security review's second round (docs/SECURITY-REVIEW-2026-10.md, "Open, needs
Tim", item 4). The fail-closed segment guard is one of the things CLAUDE.md
says never to weaken, so every option below keeps it closed.

**What is true today.** When the gateway starts, and again whenever the kids'
USB network card disappears and comes back, `segment_guard` in
gateway/entrypoint.sh listens for eight seconds. Any packet from UDP port 67
(or DNS from outside the island's network) and it refuses to bring the island
up, raises an `urgent` alert in category `gateway`, sleeps 60 seconds and
listens again. Nothing else makes it run: losing cable signal does not, and
nothing a device on the wire sends can restart the gateway. It runs on a
deploy, an upgrade, a reboot, a power cut, a Docker restart, or the USB
adapter being reseated.

**A correction to the review's wording.** The review says the packet "keeps
the kids' network off until it is restarted again". It does not: one packet
costs about a minute, because the guard listens again after 60 seconds. To keep
the island down, a device has to keep sending, at least once in every
eight-second listen, for as long as it wants the island down. A script does
that easily. What the review got right is the direction: down, never
unfiltered.

**What a child can do, and what it buys them.** A child with a laptop who
leaves a DHCP-shaped sender running can keep the island down for as long as
the laptop is on and near the wire, starting from the next restart. While it is
down, every device on the kids' wifi has no internet, theirs included, so it is
no route to unfiltered browsing on its own. Two things make it worth deciding
anyway:

- **It pushes a tired parent towards the fallback.** docs/OPERATIONS.md, "When
  it is genuinely broken", tells a stuck parent that "the honest fallback is to
  plug the kids' access point straight into your main router". That fallback
  has no filter, no budget, no bedtime and no safety alerts, and on 2026-09-30
  it went unnoticed for two days. A child who knows that has a reason to keep
  the guard tripping.
- **It is noisy in the wrong way.** Each retry writes a new urgent `gateway`
  alert, about one every 68 seconds, with no dedupe. `genkan-notify` groups
  them per run and its urgent cap is 12 an hour per route, so a parent gets up
  to 12 messages an hour, each saying only "the gateway raised something at
  start-up". The `gateway` wording is priority 4, so do-not-disturb holds them,
  and the morning brings a pile.

**The options.**

1. **As now.** Fail closed, retry every minute, alert every minute. Costs
   nothing to keep; the costs are the two above.
2. **Fail closed, and make the trip something a parent can act on.** Nothing
   changes about when the island comes up. What changes is what the parent
   learns: one alert per trip, not one per minute (the first trip, then at most
   one an hour while it keeps tripping, and one "came up" when it clears); the
   alert carries the sender's hardware address (`tcpdump -e`), which the
   dashboard matches to a device where it can, "sent as", since an address can
   be forged; its own words, saying the kids' network is off on purpose and
   comes back by itself within a minute of the sender stopping; and a line in
   OPERATIONS.md's fallback section: before plugging the access point into the
   house router, check whether the guard is tripping and on what.
3. **Ask more of a packet before tripping.** Trip only on a well-formed DHCP
   reply (a BOOTREPLY with the DHCP magic cookie and an offer or an
   acknowledgement), heard twice. Every real router sends exactly that, so the
   guard is no weaker against the failure it exists for. It stops the lazy
   version (a few bytes of anything from port 67) and nothing more: a child who
   runs a real DHCP server, or copies one offer, still trips it. Some code in
   the guard for a small gain.
4. **Let a parent wave one sender through.** A parent-only command that tells
   the guard to ignore one hardware address for the next start. That weakens the
   guard, it is beaten by changing the address, and a parent at 3am may wave
   through the house router itself. Listed so it is not proposed later by
   accident. **Not proposed**: it breaks the never-weaken rule.

**Proposed: 2.** The guard is right to stay closed; what is wrong is that a
parent gets a stream of messages that say nothing, and the only advice on
paper is the one fallback with no controls in it. Fix what the parent hears
and what OPERATIONS tells them, and keeping the island down stops being a
lever: the parent learns that a device on the kids' wifi is doing it, switches
that device off, and the island comes back by itself. Option 3 can follow if
the lazy version turns up in practice.

**The lock screen.** A new category, `guard`, so the start-up trip has its own
words instead of `gateway`'s general ones. No child's name (`name_ok` false),
and nothing in the detail but the packet line and the hardware address, never
a device label, which can contain a child's name:

> **Genkan: the kids network is waiting**
>
> While starting, Genkan heard another DHCP server on the kids network, so it
> has kept the kids network off rather than fight it. It tries again every
> minute and comes back by itself when that stops. Please do not plug the kids
> access point into the house router to fix it. The detail is on the dashboard
> at home.

Priority 4, so it respects do-not-disturb: a kids' network that is off at 3am
is safe, and the parent can deal with it in the morning.

**Migration.** A wording row for `guard` (seeded, `ON CONFLICT DO NOTHING` as
the rest). The gateway raises `guard` instead of `gateway` for a trip, and
coming up healthy acknowledges both, as it already acknowledges `gateway`.
OPERATIONS.md gains the line about checking the guard before the fallback.

**Checks needed** (test/container-test.sh already has a fresh container on a
wire carrying foreign traffic, which is where these go):

- a sender running through start-up keeps the island down: no address on
  kids0, no firewall loaded (this is the existing refusal check, kept);
- the island comes up by itself within about 70 seconds of the sender
  stopping, with no restart, which is the claim the corrected wording makes;
- a sender running for five minutes raises one `guard` alert, not five;
- the alert's detail carries the sender's hardware address, and no device
  label even when the address belongs to a labelled device;
- when the island comes up, the `guard` alerts are acknowledged;
- under option 3 only: a few bytes from port 67 do not trip the guard, a
  well-formed offer does, and so does a bridged real router (the existing
  foreign-traffic check).

## An iPad on the house wifi has an address Genkan has never seen (PROPOSED, 2026-10-20)

**Status: proposed. Needs Tim.** Nothing here is built. Left for a person by
research/commit-review-2026-10-15.md ("Left for a person", item 4).

**What is true today.** The segment watch's first job is to notice a child's
device on the house network, where Genkan cannot filter, meter or put it to
bed. It reads the box's neighbour table on the house side and matches each
hardware address against the addresses Genkan knows for the children's
devices, then raises a `house-lan` warning (at most once per device every six
hours).

The addresses Genkan knows are the ones the devices use on the **kids'**
wifi. An iPad, and an Android phone, by default uses a private address that
is **different for each network** and stable on each (docs/DEVICE-IDENTITY.md).
So:

- When the kids' access point itself ends up on the house network, as it did
  from 2026-09-30 to 10-03, the iPad keeps its kids' wifi address, and the
  watch matches it. That case works, and it is the case the check was built
  for.
- When a child's iPad **joins the house wifi**, it uses the private address it
  has for that network, which Genkan has never seen. The watch matches
  nothing. That is not evasion: it is what an iPad does by default. The
  `house-lan` wording ("If that was not on purpose, it has joined the house
  wifi") describes a case the check mostly cannot see.

**What a child can do.** Join the house wifi, if they know its password (or
it is saved on the device from before), and have the internet with no filter,
no budget and no bedtime, unseen. Turning on "Private Wi-Fi Address" is not
even needed; it is the default. A child who knows more can choose the
"Rotating" setting a recent iOS offers, which changes the address from time to
time, and that also defeats option 2 below.

**The options.**

1. **Say so, plainly, and leave it.** README, HOUSEHOLD-SECURITY.md and the
   device's row on the dashboard say that a phone or tablet on the house wifi
   uses a different address there and Genkan will not notice it. The real
   control is the house wifi's password: children should not have it, and a
   device that has it saved should forget it. Costs nothing; catches nothing.
2. **Let a parent record a device's house-wifi address.** On the iPad,
   Settings, Wi-Fi, the house network, (i), shows its "Wi-Fi Address" for that
   network. A parent copies it into Genkan as a second address for the device
   (a new `device_macs` table, or one optional `house_mac` column), and the
   watch matches either. It works while the setting is "Fixed", which is the
   default, and fails when the network is forgotten and rejoined or the setting
   is "Rotating", both deliberate acts, which docs/DEVICE-IDENTITY.md already
   treats as a signal worth seeing. Needs a parent to do it once per device,
   with the device in hand.
3. **Recognise the device another way.** Listen on the house side for the
   device's DHCP request when it joins and compare what it sends (the name it
   announces, the list of options it asks for) with what the same device sent
   on the kids' wifi. Unproven: whether an iPad with a private address
   announces its name at all has not been checked on this household, the name
   is set by whoever holds the device, and the list of options identifies a
   kind of phone, not a phone. It would also put child-controlled text into an
   alert. A research question, not an option to build yet.
4. **Turn private addresses off on the children's devices.** For both
   networks, on each device, so it uses its real address everywhere and the
   watch matches it. A setting on the device, which the child can turn back
   on, unless the device is managed (a configuration profile can turn it off,
   which is outside Genkan). Advice, not a feature.

**Proposed: 1 and 2 together.** Option 1 is owed whatever else happens: the
check is promising more than it does, and the project's rule is that a limit is
stated as plainly as a win. Option 2 is cheap, honest about when it stops
working, and turns the common case (a child's iPad that has the house password
saved) from invisible into a warning. Option 3 stays a research note until
somebody captures what this household's iPads actually send.

**The lock screen.** Under option 2 the alert is the existing `house-lan`
one, which names the child by design, because it is about the house's setup,
not a child's browsing (docs/NOTIFICATIONS.md lists it, `name_ok` true):

> **Genkan: a child's device is on the house wifi**
>
> Aroha has a device on the house network, where Genkan cannot filter or meter
> it. The detail is on the dashboard at home.

(Aroha is the test suites' made-up child; the real message carries the
parent-set `children.name`.) Nothing a child controls goes into it: the match is on a
hardware address, and the label is the parent's. Under option 3, if it is ever
built, the announced name must never reach the alert or the lock screen, only
the fact that a device matched.

**Migration.** Option 2: a table or column, loaded idempotently through
config/db/load.sh, a `genkan` verb to set it, and the field on the Devices
page. The watch's query matches on either address. Nothing changes for a
device with no second address.

**Checks needed.**

- test/schema-test.sh: the new table or column loads twice, refuses a
  malformed address, and refuses the same house address on two devices;
- a segment watch test with a stand-in neighbour table (the watch reads `ip -j
  neigh`, so a stand-in `ip` first on PATH is enough): a device's kids' wifi
  address seen on the house side raises `house-lan` (today's behaviour, kept);
  its recorded house wifi address raises it too; an unknown private address
  raises nothing; a second sighting within six hours raises nothing;
- the alert names the child and the device's label, and nothing else;
- test/db-role-test.sh: `kids_portal` cannot read or write the second address,
  and the agent role writes it only through the `genkan` verb's grant;
- docs: the device page says, beside an iPad or a phone with a private
  address, that Genkan will not see it on the house wifi unless its house
  address is recorded.

## Where the digest itself may go (PROPOSED, 2026-10-20)

**Status: proposed. Needs Tim.** Nothing here is built, and it needs a change
to PRIVACY-CHARTER.md before it can be. The design is in docs/NOTIFICATIONS.md,
"Sending the digest itself: a private route".

**The gap.** The Monday message is built (`genkan-notify digest`, the
`weekly-digest` alert, `kids-weekly-digest.timer` installed and disabled). It
says the digest is ready and, on a route that asks for detail, gives a
household summary that names nobody. The digest itself names each child,
lists their top ten sites and, under "Worth a chat", their alerts and every
watch-list match by domain and time, self-harm included. It is only on the
Week page and in `genkan-report`, so a parent away from the tailnet cannot
read it. Sending it needs a route kind that may carry names and sites, and
there is none: ntfy and webhook messages land on lock screens, so they may
not.

**What the charter says today.** P5: no browsing history is uploaded
anywhere. P6: one audience, the child's own parent, and "the one documented
way a report leaves the house is a parent hand-editing a systemd unit to pipe
`genkan-report` through their own mailer to their own address ... turning it
into one is a charter change." So whichever kind is chosen, this is that
change, and it has to be stated as plainly as P1's one exception is.

**The three candidates.** Each would be a kind in `genkan-notify`'s `PY_SEND`,
not a separate sender.

| | Email (SMTP to the household's server) | Matrix (a room on a homeserver) | Signal (through signal-cli) |
|---|---|---|---|
| What leaves the box | the digest, over TLS to the SMTP server | the digest, over TLS to the homeserver | the digest, end-to-end encrypted, through Signal's servers |
| Who can read it there | whoever runs the mailbox. For most families that is a mail provider, which stores it in plain text, indexes it and keeps it until the parent deletes it. Private only if the mailbox itself is self-hosted | whoever runs the homeserver. Private when the household runs it and the room does not federate; on a public homeserver, the operator | nobody but the recipient's devices. Signal sees that the box's number messaged the parent's number, weekly |
| New software on the box | none: Python's `smtplib` | none for an unencrypted room (plain HTTPS, `urllib`); an encrypted room needs a client library with its own key store | signal-cli (Java), or its REST wrapper as another container, kept current as Signal changes |
| What the household needs first | an SMTP account | a homeserver, an account for the box, a room | a phone number for the box, registered to Signal |
| Duplicates on retry | possible if a connection drops after the server took it; a fixed `Message-ID` lets mail clients fold them | none: the transaction id (route and alert) makes a retry the same event | depends on signal-cli |
| "Sent" means | the server accepted it; a later bounce is never heard | the homeserver stored it in the room | signal-cli handed it on |

**Charter fit.** None of the three is telemetry (P1): the content is about one
household's children, for their parent, at an address the parent typed. P2
holds for all three because the digest is not something that matters to
Genkan working: if a route breaks, the Week page is still there. P5 and P6 are
the ones that move:

- **Email** to an ordinary mailbox is a child's browsing history sitting with
  a mail provider indefinitely. It is exactly the hand-edited path P6 already
  describes, made supported and tested, which is an honest improvement on a
  shell pipe nobody tests, and it is still history leaving the house.
- **Matrix** on the household's own homeserver keeps it in the house in the
  sense that matters. On a public homeserver it is the email case with a
  different operator.
- **Signal** keeps the content from everybody but the parent, and pays for it
  in an unofficial client, a phone number tied to the box, and a dependency
  that breaks on Signal's schedule rather than the household's.

**What every kind shares.** Whatever is chosen, these hold, and the tests below
check them:

1. Off by default twice: no route exists until a parent adds one, and the
   digest goes only on a route with `include_digest` on, which the schema
   allows only on a private kind.
2. The part a lock screen preview shows is the safe wording (the
   `weekly-digest` title and body, which name nobody). The digest is below it,
   or attached.
3. Categories whose wording row has `detail_ok` false (`self-harm`, `tor`,
   `darknet`, `drugs`, `extreme`, `proxy-vpn`) appear in the sent digest as a
   count, never a domain or a time. "Worth a chat" says "One care thing this
   week. It is on the dashboard at home; read it somewhere private."
4. One route, one destination, typed by a parent. No list, no default, no
   second recipient field.
5. All other alerts on a private route keep exactly the ntfy rules: `name_ok`,
   `detail_ok`, `include_detail`. A private kind widens nothing for them.

**Proposed: email first, then Matrix; Signal not built.** Email because every
parent has a mailbox, it needs no new software and no new service, and it
replaces the untested shell pipe P6 already allows with something tested,
logged and gated. Matrix second because, for a household that runs its own
homeserver, it is the version that genuinely stays in the house, and it is a
few lines in the same sender. Signal is not proposed: the privacy is the best
of the three, but shipping an unofficial client that must track Signal's
changes is the kind of dependency P2 warns about, and a household that wants it
can already run signal-cli's REST service behind the existing `webhook` kind
for the ready message (not the digest, which a webhook may not carry).

**The charter change it needs**, to sit in P6 in place of the sentence about a
hand-edited systemd unit, and to be referred to from P5:

> **The weekly digest, by a private route (added when built).** A parent may
> add a route of kind `email` or `matrix` and switch on `include_digest` for
> it. Each Monday, once the parent has enabled `kids-weekly-digest.timer`,
> Genkan sends that route last week's digest: each child's name, time online,
> metered minutes, top ten sites, what they earned, and "Worth a chat", in
> which every category the notification wording keeps private (`detail_ok`
> false) is a count with no site and no time. It goes to the one address or
> room the parent typed for that route, from the household's own box, through
> the mail server or homeserver the parent named. Whoever runs that server can
> read it: for most email, that is a mail provider. Nothing is sent with no
> route, with the switch off, or with the timer off, and nothing else about a
> child goes by this path.

**Migration.** `notify_routes_kind_ck` gains `matrix` (and loses nothing).
`notify_routes` gains `include_digest boolean NOT NULL DEFAULT false` with a
CHECK that it is false unless the kind is private. `genkan-notify add|set`
gain `--digest yes|no` and refuse it on ntfy and webhook. `PY_SEND` gains the
two kinds, reading the server settings from the environment so they never sit
in the database or on a command line. The `weekly-digest` alert gets a
three-day horizon on a digest route instead of twelve hours. The Settings and
Notifications pages say, beside the switch, exactly what the charter text
above says.

**What Tim must supply**, names only (values in the gitignored files or on
the route): for email, `GENKAN_SMTP_HOST`, `GENKAN_SMTP_PORT`,
`GENKAN_SMTP_USER`, `GENKAN_SMTP_PASSWORD`, `GENKAN_SMTP_FROM`,
`GENKAN_SMTP_TLS`, and the recipient address as the route's target; for
Matrix, `GENKAN_MATRIX_HOMESERVER`, the room id as the target and the box's
access token as the route's token. And the decision: whether this household's
digest may sit in its mailbox at all.

**Tests needed** (test/notify-test.sh already runs a local stand-in server and
never touches a real address; these extend it):

- a stand-in SMTP server on loopback (Python's standard library can be one)
  and a stand-in Matrix endpoint: an alert goes out with exactly the wording
  rules ntfy gets, and a route without `include_digest` sends the Monday
  message with no digest in it;
- with `include_digest`: the subject and first lines are the safe wording and
  name nobody; the digest below names the children and their sites;
- a self-harm alert and a self-harm watch-list match in the week: the sent
  digest says "one care thing" and carries neither the domain nor the time,
  while the Week page and `genkan-report` still show both;
- `include_digest` is refused on ntfy and webhook, by `genkan-notify` and by
  the schema;
- the SMTP password and the Matrix token never appear in `notify_log`, the
  journal or a command line (a stand-in `python3` first on PATH that records
  its arguments, as the PIN tests propose);
- a server that refuses or times out: nothing written to `notify_sent`, the
  route waits and retries, and the digest still goes when the server comes back
  within three days, once;
- the same alert retried after a dropped connection is one Matrix event (same
  transaction id), and one `Message-ID` by email;
- the public demo, which has no routes, still sends nothing by either kind.

## A child may suggest a goal, and a parent decides (2026-10-20)

A goal used to be something only a parent could set. A child can now suggest
one from their own page (`/me`): "no more than 5 hours of video a week", with
a sentence of why if they like. It follows the chore claim exactly. The child
asks; the suggestion waits on the parent's Home page under "Waiting for your
OK"; "Set it" writes the goal as if the parent had typed it, and "Not this
time" records the answer and sets nothing. Until then nothing changes, and a
goal never switches anything off in any case.

**Who may ask.** A suggestion is a write in a child's name, so it takes the
portal's write gate, the same as a job claim: the child's own device, or a PIN
session only in a household that lets a PIN earn (docs/KIDS-PORTAL.md, "a PIN
proves who is asking, not whose device this is"). How the child was known is
kept (`via`), and Home marks a suggestion made by PIN, because a sibling with
a borrowed PIN is exactly who might type one.

**What holds it.** The database, not only the page: `kids_portal` may insert
only the asking columns of `goal_proposals`, so it cannot write a status, an
answer or a goal; `kids_app` may record the answer and may not insert a
suggestion or change what the child said; a trigger caps suggestions at three
a child a day, under a per-child lock so two sent together cannot both slip
in; and one suggestion may wait per thing measured. The yes is one SQL
statement that writes the goal and the answer together, so a second click
finds nothing waiting.

**The charter's questions.** What it stores: the goal a child asked for and,
if they wrote one, up to 200 characters of why, shown escaped on both pages.
Who reads it: the child (their own, on `/me`) and their parents (Home). When
it is deleted: not yet by anything, which is the same as `earn_claims`, the
table it copies. At most three short rows a child a day; a retention rule for
both belongs in `retention` and `bin/genkan-prune` together.

test/portal-test.sh proves the child's side and the parent's (a throwaway
dashboard on loopback), test/db-role-test.sh the roles and the cap,
test/schema-test.sh the table.

## Paying for learning, not just recall (PROPOSED, 2026-10-20)

**Status: proposed. Needs Tim.** Nothing here is built. The working is in
research/price-learning-2026-10.md; this is the decision it asks for.

**The problem.** LEARN-TO-EARN.md's open question: a pass pays the same
whether the child already knew it or learned it. The owner's position puts two
rates on that: recall worth about 15 minutes a day, learning worth about half
the time spent, so an hour's real work is about half an hour. Today three
banks a child already knows reach the full 30.

**What Genkan can see.** Not time spent learning: it sees domains, not pages
(P3), lookups, not reading time. It can see four things that go with learning:
a bank not yet mastered, its study page opened beforehand, an old mistake now
put right, and how hard the questions answered right were. The proposal pays
for that evidence and tells the child so on the result page.

**Proposed, as settings, all off until a household sets them:**

| Rule | Signal | The game a child would play | The cap that stops it | Schema |
|---|---|---|---|---|
| **Recall ceiling.** Rounds with no learning signal count towards a lower daily cap (owner's number: 15); rounds with one towards the full cap (30) | the round's own pay breakdown | dress a recall round up as learning | the caps on the rules below | `earn_settings.recall_daily_cap_min` |
| **First pass** of a bank +5; from the tenth pass the base halves | `quiz_rounds` (passes per child per bank, kept 730 days) | take banks below their year for the bonus | bonus only where the bank's year band reaches the child's year | `earn_settings.first_pass_bonus_min`, `repeat_after_passes` |
| **Read first** +5 | `quiz_study_visits` | open Read up (which shows the answers) and quiz at once; open every study page once | the visit counts only from 2 hours to 3 days before the round, and pays once | `earn_settings.read_first_bonus_min`; `quiz_study_visits.spent_round_id`; a `retention` row for the table |
| **A miss put right** +1, at most +3 a round | `quiz_answers` joined to `quiz_rounds` (a miss is bank and question: 40 question ids repeat across banks) | fail a round on purpose to plant misses | a miss counts only from a passed round, the right answer must come a day or more later, and each question pays once ever | new `quiz_question_premiums`, keyed (child, bank, question) |
| **Difficulty** scales the base, 0.8 to 1.25 | `quiz_answers.difficulty` of the right answers | fail on purpose to get an easy round (this works today, and pays in full) | bounded multiplier; now the easy round pays 0.8 | `earn_settings.difficulty_pricing` |

and `quiz_rounds.pay jsonb`, the breakdown of every round, for the child's
result page, the parent's pages and the recall ceiling.

**Not proposed: paying from `dns_log`.** It is the owner's own example (an hour
on Wikipedia) and it cannot carry money: a domain says nothing about the topic,
a lookup is not time, it is per device not per child, and paying for lookups
would make browsing a number a child is rewarded for inflating. It stays a
thing a parent reads.

**What it costs.** A recall-only child earns less than today (15, not 30), on
purpose, and that is the change a household has to explain to its children, as
with the social limit. Every number is a starting point, not a measurement:
look at a fortnight of `quiz_rounds.pay` before trusting any of them.

**The rule for whoever builds it.** Each premium is one sentence on the result
page that a child would not resent ("+5 because you read up on it
yesterday"). A rule that needs a paragraph to explain is a puzzle, and a
puzzle gets solved.

**Tests needed** (test/portal-test.sh already drives rounds through the real
grading with banks whose right answer says RIGHT):

- recall ceiling: three passes of known banks stop at 15; a first pass after
  that still pays up to 30;
- first pass: the bonus once per bank, not for a bank below the child's year,
  and half price from the tenth pass;
- read first: a visit one minute before pays nothing, a visit the day before
  pays once, and the same visit does not pay a second round;
- misses: a miss from a failed round pays nothing later, one from a passed
  round pays the next day and not the same day, and never twice;
- difficulty: a blank round followed by an easy round pays 0.8 of the base;
- every premium sits inside the daily cap, the result page names each part,
  and `quiz_rounds.pay` matches what was credited to `time_events`;
- with every setting NULL, a round pays exactly what it pays today.

## Only a parent's "on" is a release, as the rule already said (2026-10-21)

The 2026-10-03 entry above set the rule: "a safety rule that protects a
parent's decision must check that the decision was a parent's". The code
did not quite: the worker's release step counted any unblocked row it had
not lifted itself (anything but `schedule-lifted`) as a parent turning the
child back on.

A child who had run out of time before bedtime showed what that let through.
When the window opens the row is already blocked (`out-of-time`), so the
worker does not re-block it, but it records the window as its own. At
midnight the meter lifts out-of-time with `set_by='new-day'`; the next run
took that for a parent's release and left the child online until morning. A
quiz passed or a chore approved during bedtime (`earned-back`) did the same,
which is buying back a bedtime, the thing the table above forbids. No test
had a bedtime and a non-schedule lift in the same evening.

The release step now requires `set_by='agent'`. After either lift the child is
put to bed on the next run, a minute later at most. A parent's own "on" still
holds until morning. In the same review `genkan spend` was found writing
`out-of-time` over whatever block was on the row, a bedtime included, which
earning could then lift; it now leaves an existing block alone.

`test/schedule-cli-test.sh` sections 8 and 9 are the regressions ("OUT OF TIME
AT BEDTIME MUST NOT GET THE NIGHT"), through the real `genkan` and
`genkan-schedule`. Found by a read-only review of every write to
`category_state` against this table.

**Not fixed, needs a decision:** a household on the slow lane (`on_timeout =
slow`) whose child is slowed when bedtime opens is relabelled `bedtime`, and
the morning lift leaves them unblocked but still slow, which nothing automatic
then restores. Keeping both facts needs a second label on the row, a schema
change.


## A camera hub on the host (2026-11-16)

Tim asked for it in these words, relayed by the session building the hub:
Genkan "is also designed to keep your cameras safe, fully under your control,
and not exposed to the open internet. Go ahead ... get this set up properly and
locked down." The hub is a separate program on the Genkan box's own host
(streams through go2rtc, pan and tilt, snapshots, bark alerts), reachable only
over the tailnet. It needs to start connections to cameras on the island, and
until now nothing outside the island could: the forward chain's first rule
drops anything from the island to private space, the camera's replies to the
host included.

**What is allowed, exactly.** A parent names a camera with
`genkan iot set <camera> reachable_from_hub yes`. Per device only, no class
default, and only an active smart device with a reserved address can be
named (the `hub_camera_ips` view insists). Then the host, and only the host,
may open TCP 554 (RTSP) and 2020 (ONVIF) to that camera, and the replies to
those connections come back. The host's address is not typed anywhere: the
gateway reads it off its own default route every pass, and refuses one that
points out of kids0. The cameras land in `@hub_cams` through the same
reconcile loop as every other set, so a failed query leaves the set as it was,
which on a box that never had a hub is empty.

**The one rule above isolation.** The reply has to pass before
`iifname kids0 ip daddr $PRIVATE drop`, so it sits above the line the file
calls absolute. It is as narrow as nft allows: `ct direction reply`, from a
named camera, from source port 554 or 2020, to the hub's one address.
Conntrack only has a reply direction for a connection that was accepted the
other way, and the hub rule is the only way into the island from private space.
A camera starting anything towards the host, the tailnet or the house is an
original-direction packet and still meets the drop.

**What it closes while it is there.** The forward chain's policy is accept,
and nothing stopped a packet from private space (the host, the other
containers on the gateway's bridge, the house LAN, the tailnet) going INTO the
island: only the replies died. TCP could not complete, but a one-way datagram
landed. Now nothing from private space starts a conversation into the island
except the hub's. The public internet is left where it was, to NAT and to the
IoT policy, because that is where a parent's deliberately published device
(`inbound_from_wan`) is decided, and a blanket drop would have broken it.
`test/firewall-test.sh` shows the datagram landing on the old file.

**In IoT enforce mode** the policy chain drops anything from outside the island
to a smart device. It now hands the hub's RTSP and ONVIF back to kids.nft
instead, and only when the loaded firewall has the hub's sets (an older
kids.nft would reject a rule naming them, and the whole policy with it).

**The record.** Each new hub connection is counted per camera in `@hub_seen`,
and the gateway writes the new ones to its own log every pass
(`docker logs genkan-gw | grep 'camera hub'`). Not an nft `log` rule: the
kernel ignores those from a container's namespace unless the host sets
`net.netfilter.nf_log_all_netns`, which is host-wide and was left alone.

**The camera watch.** Tim asked, the same evening, that the open RTSP port be
watched and that anything unusual reach him. A chain of its own, `camwatch`,
at priority -10, writes down three things about every camera named for the
hub, and decides nothing: anything other than the hub's RTSP and ONVIF
reaching for the camera through the gateway (`@cam_probe`, source, camera and
port), the camera starting anything towards private space (`@cam_inward`),
and where it talks out to (`@cam_out`, a week). It sits ahead of the IoT
policy because both that and the forward chain drop the very packets it
exists to record; the first version, placed in the forward chain, was blind
in enforce mode, and iot-policy-test caught it. The gateway turns each new
probe or inward attempt into a `camera` alert, once per source, camera and
port a day: urgent, except the hub's own address on a port it may not use,
which is a warning (a hub setting, nearly always). `genkan iot show` prints
the hub's connections, what was refused, and the busiest places the camera
talks out to. What it cannot see: a device on the same wifi as the camera
talks to it directly, never through the gateway. The camera's password is
the only thing in that path. Outbound destinations are shown, not alerted
on: without a baseline every new TP-Link server would be an alarm.

**The host route.** The host needs a route to the island through the gateway.
The NIC warden keeps one (`KIDS_SUBNET` via the gateway's bridge address),
every pass, because a container restart can move the gateway. A route opens
nothing by itself; the rules above decide.

**Honest limits.**
- Any program on the host can be the hub. The firewall sees an address, not a
  program, and this box runs other projects. The camera's own login is what
  stands between them and the stream. A host-side rule by user id would
  narrow it further; it is not built.
- RTSP must run over TCP (interleaved). RTP over UDP would be the camera
  starting conversations to the host, which stays refused, so the hub must ask
  for TCP. ONVIF events must be pulled (PullPoint), not pushed, for the same
  reason.
- The camera's own internet is a separate decision. For the Tapo, Tim chose
  (2026-11-16, relayed) to keep TP-Link's cloud for now, during a 30-day trial
  of its encrypted cloud service: `internet_out vendor`, which is only enforced
  when the household's IoT mode is `enforce`, and that mode covers every smart
  device in the house, not one camera.

Tests: firewall-test 48 to 71 (the hub, the one-way datagram, a device nobody
named, another container on the bridge, the watch and the gateway's own alert
code), iot-policy-test 39 to 50 (the hub and the watch in enforce mode),
schema-test 120 to 122, db-role-test 146 to 149; notify-test, alerts-test and
container-test unchanged and passing.

### The hub itself, phase one (2026-11-17)

Tim then asked for the whole camera hub to live in this repo rather than as a
separate project (relayed by personal-assistant-07, which handed it over).
Phase one is the Cameras page (dashboard/cameras.mjs), the stream server
(go2rtc, config/cameras/compose.yaml, run by bin/genkan-cameras) and
test/cameras-test.sh. docs/CAMERAS.md is the how-to. Decisions in it:

- **go2rtc, on the host's network.** It has to come from the one address the
  gateway lets through, so it cannot sit on a bridge of its own. Every server
  it has is switched off except its API, on 127.0.0.1, behind a password.
- **go2rtc 1.9.12 or later, with `local_auth: true`.** Checked on this box:
  1.9.9 and 1.9.10 answered requests from localhost with no password, or the
  wrong one, whatever the config said, and this box runs other people's
  projects. 1.9.12 refuses them.
- **Fragmented MP4 for the live view, not MJPEG or WebRTC.** Plays in a plain
  `<video>`, needs no re-encoding (MJPEG would cost a CPU core per viewer), and
  passes through the dashboard's existing proxy without WebSockets or a UDP
  port. A second or two of delay is the price.
- **Nothing kept.** The stream and the snapshot are piped to the browser with
  `cache-control: no-store` (go2rtc's own caching header is not passed on).
  No recording, no thumbnails on disk.
- **ONVIF spoken directly**, three SOAP calls with a WS-Security digest, to the
  camera's own address only: a service address the camera hands back is used
  for its path, so a camera cannot point the dashboard at another machine.
- **Logins keyed by MAC** in secrets.env, read as data, never sourced, never
  printed: every output of genkan-cameras masks them raw and URL-encoded,
  because a failing stream logs the URL it tried, login included.
- **The live view is a GET**, like every other page: the tailnet is the
  perimeter for reading, and anyone who can open the dashboard can watch. The
  controls are POSTs behind the token and the cross-site guard.

Not built: bark alerts, chat control, the Yi outdoor camera, the lock.

### Bark alerts, phase two (2026-11-17)

`genkan iot set <camera> bark_alerts yes` asks `genkan-barkwatch`
(config/cameras/barkwatch/) to listen. Decisions in it:

- **The sound comes from go2rtc's API** (`stream.mp4?mp4=flac`), behind its
  password, sharing go2rtc's single connection to the camera with the live view:
  a Tapo serves only a couple of streams at once. Not go2rtc's RTSP server:
  checked here, 1.9.12 lets any local program into that whatever password it is
  given, so it stays off.
- **YAMNet, on this box.** Google's open sound classifier (Apache 2.0), about
  4 MB, fetched at build time and checked against a pinned SHA-256. On the ESC-50
  recordings used by the test, the dog scores 0.85 to 0.94 in the second it
  barks and birdsong never passes 0.06, so a second counts at 0.3. Dog, Bark,
  Yip and Bow-wow count; a whimper does not.
- **"Sustained" means a barking minute (three barking seconds) five minutes in a
  row**, then one alert and none from that camera for an hour. A gap in the sound
  starts the count again. These are the personal-assistant session's suggested
  numbers, not Tim's; they are settings.
- **Nothing kept.** Sound is decoded and scored in memory and dropped; only the
  per-minute counts live, in memory.
- **PyAV, not ffmpeg.** The same decoding with no apt packages: the image went
  from 1 GB to about 500 MB.
- **A warning, not urgent**, so quiet hours hold it until morning.

Found on the way: on a freshly installed database `kids_app` could not add an
alert, so every gateway alert (the segment guard, a failed reconcile, the new
camera watch) failed silently on a new household. The live box had the grant
from an old manual step. grants.sql now gives kids_app SELECT, INSERT and
UPDATE on alerts, and db-role-test holds it.

### A review of all three, and what changed (2026-11-17)

An adversarial read of the hub, the watch and the bark listener found, and this
fixed:
- **The watch could hold up bedtimes.** A device using a camera's address and
  scanning the house network wrote one tuple per port, and the gateway raised
  one alert per tuple, each a database round trip, inside the reconcile loop.
  Now the sets are capped (4096), alerts are grouped (per source and camera, or
  per camera reaching inward, a day), at most three a pass, and the watch runs
  beside the loop, not in it. 300 tuples: one alert, 52 ms.
- **Address theft.** The gateway pins each hub camera's address to the MAC in
  its devices row (a permanent neighbour entry), so a device that takes the
  address never receives the hub's connections or its login. The NIC warden
  pins the host's address inside the gateway to the host's own bridge MAC, so
  a container on the shared bridge cannot collect the hub's replies. The hub
  rules also refuse anything arriving from kids0. Not done: a Docker network of
  the gateway's own; Tim judged the remaining in-house risk not worth it.
- **DNS rebinding.** The dashboard now refuses a Host it does not answer to
  (its address, loopback, this machine's name, `*.ts.net`, `DASH_HOSTS`), so a
  web page cannot read it, or the cameras, through a name of its own. Older
  than the hub; the hub made it matter.
- **Least privilege.** The bark listener gets its own role, `kids_bark`.
  `kids_app` may add an alert and mark one seen, nothing more (grants.sql now
  revokes the old table-wide rights a household box can carry, and
  schema-goals.sql granted UPDATE on the whole table; both narrowed).
- **Smaller:** invalid-state packets from private space are dropped as well as
  new ones; the compose project is named, so `--remove-orphans` can only touch
  Genkan's containers; go2rtc's password must be YAML-safe and a camera's name
  is cleaned in SQL, so neither can add a line to go2rtc's config; live views
  are capped at four per camera; a failed bark alert is retried; a direction
  borrowed from JavaScript itself is refused.

### The page, made like the camera's own app (2026-11-17)

Tim asked for the Tapo app's experience: full quality and 720p, sound, pan and
tilt "and everything". The Cameras page now has both streams (go2rtc serves
`cam<id>` from stream1 and `cam<id>_sd` from stream2, each opened only while
watched; the bark listener uses the smaller one), sound (FLAC in the MP4, with
a no-sound fallback for a browser that cannot play it), a round pad that moves
while held and stops on release (the dashboard stops the camera itself
GENKAN_CAMERA_HOLD_MS after the last "keep moving", so a closed tab cannot
leave it turning), and the camera's own saved positions over ONVIF. Talk-back
is not built: a Tapo does it over its own protocol, not ONVIF.

The dashboard's nine pills became one menu (Tim, the same night: "a burger
menu with everything in it and nice icons"), with an inline-SVG icon per page
and the current page named in the top bar. It is a details element, so it
needs no script to open.

### First live run: the camera wants a local caller (2026-11-17)

On the first deploy the host's SYNs reached the camera and nothing came back:
a Tapo ignores a caller from outside its own subnet. The gateway now
masquerades the hub's RTSP and ONVIF connections as its own island address
(192.168.60.1), only those, in postrouting. The reply is un-NATed before the
forward chain, so it still meets the narrow reply rule there. The camera watch
and every other rule are unchanged; firewall-test checks what the camera sees.

### The kids' adapter mangled forwarded checksums (2026-11-17)

The same first live run, after the NAT fix: the gateway itself could reach the
camera, the host through the gateway could not, and tcpdump showed the SYN
leaving kids0 with nothing back. Turning off transmit checksum offload on the
USB adapter (`ethtool -K kids0 tx off`) fixed it at once: packets that started
on this host crossed the bridge with their checksum still to be filled in, and
the adapter's offload did not fill it in correctly once forwarded. The NIC
warden now keeps offload off on kids0 every pass (a replug or a new gateway
container resets it). Internet traffic to the island already carries complete
checksums, so it costs only the host's own connections; the speed test is the
check that it has not cost the children anything.

### The first camera alert was the Tapo app (2026-11-17)

Minutes after the deploy the watch raised an urgent alert: the camera had
tried two high UDP ports on 192.168.50.26, which is Tim's own phone on the
house wifi, 17 small packets each. That is the Tapo app opening a direct
peer-to-peer link to the camera; the isolation refused it and the app went
through TP-Link's cloud, as designed. A camera's UDP to a high port inside the
house is now recorded apart (`@cam_p2p`, shown by `genkan iot show`) and not
alerted. TCP inward, or UDP to a port below 1024, is still urgent: that is a
camera knocking on doors.

### Bark alerts by bout, set per camera (2026-11-17)

Tim: five minutes was too long and "no more than one an hour is not correct";
he wants to know when they are barking a lot, and a settings page. The rule is
now a bout: two barking minutes in a row start it and alert, a reminder every
ten minutes while it carries on, ten quiet minutes end it. No hourly cap. Every
number is a per-camera policy field (`bark_*` on device_policy, defaults in
device_policy_effective), set on the new Camera settings page, which writes
only through `genkan iot set`, or from the CLI. "Come through during quiet
hours" sends it as urgent. The listener rereads them every minute.

### Texts and WhatsApp through a command route (2026-11-17)

Tim asked for barks and camera events by SMS or WhatsApp, through the SMS
gateway already on this box, until the dashboard can push to his phone itself.
Rather than teach genkan-notify one gateway's API (and name a commercial
product in a public repo), there is now a generic `command` route kind: a
program in /etc/genkan/notify.d sends the message its own way. genkan-notify
runs as root, so the program must be a real, owner-only file in that root-owned
folder, runs as its owner, gets the message only in its environment, and is
re-checked at every send. The household's own sender lives outside the repo.
notify-test 57 to 64.

### The live view over a WebSocket, and a page like the Tapo app (2026-11-17)

The plain MP4 view lagged seconds behind the Tapo app, and jumping it to the
newest frame made the browser restart the download (a few seconds of video,
then a stall, over and over; reverted). The view is now go2rtc's MSE over a
WebSocket, proxied by the dashboard at /cameras/<id>/ws with go2rtc's password
added there: MediaSource can sit on the newest frame (about half a second
behind, checked in Chromium on a test pattern), trims what it has played, and
reconnects. A WebSocket is outside the same-origin rules, so the Origin must
be the dashboard and the Host one it answers to; a browser with no
MediaSource gets the plain MP4. The page follows Tim's screenshots of the
Tapo app: overlays on the picture, an icon row, the round pad, saved
positions, and in full screen a back arrow, a pull-out strip and a
see-through joystick. Record, talk and call say they are not built yet.
Found on the way: the page's script ran before the dashboard's own and left
the saved positions empty; it now starts after the page has loaded.
cameras-test 83 (the WebSocket's handshake, password, and refusals).

### The dashboard as a phone app, with web push (2026-11-17)

Tim asked for the dashboard installable on his phone, with its own push
notifications. A manifest and a small service worker (it caches nothing: a
stale Genkan page is worse than none) make it an app; web push is a new route
kind, `webpush`, one route per phone, so severity, quiet hours, never-twice and
the rate all apply. The sender is Node's own crypto (RFC 8291 encryption,
RFC 8292 VAPID), no dependency, installed by deploy beside the other workers.
The encryption is checked by a stand-in phone decrypting it in the test.
Decisions in it: a subscription endpoint must be https on a known push
service (an open endpoint would let a subscriber make this box POST to the
gateway, the database or the house LAN); a phone that unsubscribes is removed
the first time its push service says 404 or 410; the endpoint is never shown;
a webpush route cannot be made by hand. What leaves the house is an encrypted
message to the phone's push service, which learns only that something was
sent. Needs a VAPID key pair in secrets.env, once (`node dashboard/webpush.mjs
keys`). webpush-test 25.

### Motion alerts from the camera's own detection (2026-11-17)

Tim wanted motion alerts as an option, and asked whether reading the SD card or
comparing stills every second would be the efficient way. Neither: the Tapo
already detects motion, people, pets and vehicles, and says so over ONVIF
events (checked on the camera: PullPoint supported; Motion, People, Tamper,
Intrusion, LineCross and a TP-Link smart event offered). The dashboard holds
one PullPoint subscription per camera with motion alerts on, renews it, and
raises one `motion` alert when a chosen detector turns true, then nothing from
that camera for its gap. No video is decoded here, and nothing is kept. Each
detector is read generically from its `Is<Kind>` item, so a camera's own
smart events count without naming them. The subscription's address is used
for its path only, at the camera's own address. cameras-test 89.

### Recording on motion, and a cloud copy the household owns (2026-11-17)

Tim asked for motion-triggered recording, a 14 day loop, and a copy in R2 or
Google Drive "so if they bashed and stole the camera straight away, it would go
up to the cloud". Decisions:

- **The dashboard records, not go2rtc.** It reads go2rtc's 720p stream (the one
  barkwatch already holds, so no extra camera connection; the Tapo app copes
  badly with more) through a pipe into ffmpeg, so go2rtc's password is never on
  a command line. 2K would mean a second connection all day: left for later.
- **A memory buffer gives the seconds before.** Pieces are cut every 6 seconds
  into a tmpfs and dropped unless a clip wants them, so nothing outside a clip
  touches the disk.
- **The camera's own detection decides**, read from the motion watch's
  PullPoint subscription (state, not just alerts), the same "what counts" as
  motion alerts. A detector stuck on for ten minutes is taken as stuck.
- **R2, not Google Drive**: plain S3 with a key scoped to one bucket, no OAuth
  refresh tokens on the box, 10 GB free. Any S3 store works. Signing is our own
  SigV4 (no dependency), checked byte for byte against botocore in the test.
- **Encrypted before it leaves (age).** Footage of children should not be
  readable by the storage provider, or by anyone holding the Cloudflare
  account's broad API token (which this box's other agents use). Only the
  public half of the key is on the box; the parent keeps the private half.
- **Sent as made, oldest first**, so a smashed camera has sent all but its
  last seconds, and the approach (the seconds before) goes first.
- **Two clocks.** record_keep_days (box, 14, up to 60) and record_cloud_days
  (cloud, 30, up to 365): Tim wants a month away to be one setting. The cloud
  is pruned from the box's own list of what it sent, by signed DELETE.
- **Playback after the Tapo app and Frigate**: player, day chips, a 24 hour
  timeline coloured by what was seen, filter chips, thumbnails, play all.

recording-test 37; cameras-test 89.

### The camera's app attempts: quiet for a peer or two, an alarm for a spread (2026-11-17)

Tim's home page carried an urgent alert: the Main area camera "tried to start
a connection" to his own phone on a high UDP port. That alert came at 01:38,
before the 01:46 change that files a camera's high-port UDP to private space
under cam_p2p, unalerted. The brief was to go further and quiet only peers
the camera had first heard from, learned from the phone's own packets. That
cannot work here: the phone never reaches the camera through the gateway (the
house router has no route to the kids' network; nothing has ever landed in
cam_probe from it). The Tapo cloud hands the camera the phone's LAN address
and the camera tries it, so there is no reply to learn from. What was done
instead keeps the safety the brief asked for: high-port UDP to one, two or
three house machines in a day stays quiet (still refused), and a camera that
reaches more than three different machines that way raises one urgent alert
a day, because no app does that and a scan dressed as one would. TCP and low
ports alert exactly as before. firewall-test 82.

### Several cameras, named, and added from the box (2026-11-17)

Tim is buying an outdoor front door camera and another indoor one, and wants
the dashboard to handle several like the camera apps do. Cameras opens on a
tile per camera (a still from the 720p stream every 10 seconds, so tiles cost
no 2K connections; badges for recording, motion and a missing login), each
opening a live view with name buttons to switch; playback switches the same
way. Names are set in Camera settings through `genkan name`, and the gateway's
camera watch now names the camera with its address. A camera seen on the
network but not on the hub is offered with `genkan-cameras add <address>`,
which takes the camera account login at the box's terminal: a web form that
accepts camera passwords would be a new thing to attack, and adding a camera
is rare. The dashboard re-reads camera logins from secrets.env when it
changes (as data, never run), so an added camera works without a restart.
Recordings moved to a drive of their own (GENKAN_RECORDINGS_DIR); the recorder
never creates that folder, so an unmounted drive records nothing rather than
filling the system disk. A Tapo hangs up a PullMessages wait past about 10
seconds (found on the live camera), so motion is asked for every 5.
cameras-test 100, recording-test 40, firewall-test 83, container-test 37.

### Recording that recovers on its own (2026-11-17)

A review of the recorder found it assumed nothing would go wrong. A hub
restarted mid-stream left ffmpeg waiting for ever, with no error on the page;
it now ends the input when the stream closes, and a watchdog restarts a
stream that makes no new piece for 30 seconds. A clip cut off by a dashboard
restart (or by recording being switched off mid-clip) was never joined, so it
sat invisible until its days ran out; prune now joins any pieces with no clip
and no recorder working on them, three tries at most. A clip that could not be
read (a drive pulled mid-play) crashed the whole dashboard, and every seek
left a file open; clips are now served with pipeline. During a store outage
each minute's prune queued every waiting piece again, so retries multiplied
and the "waiting" count ran high; one set now holds every piece that is
queued, going up or waiting, so each is tried once at a time. The cloud's list
was rewritten from a copy read before the deletes, losing pieces that went up
meanwhile (left in the bucket for ever); it is now read again and only the
deleted rows leave. A clip deleted while the store was busy is marked due
first, so the minute's prune finishes the job. deploy.sh makes the recordings
folder only on a drive other than the system disk, since an unplugged drive
leaves its empty mount point behind. recording-test 55, cameras-test 101.

### Phone push and camera setup, after a review (2026-11-17)

A second review, of web push and genkan-cameras, found no crypto errors but
seven real problems. Camera and cloud passwords went to python3 and curl as
arguments, readable by any user on the box in /proc; they now travel in the
environment or on stdin. secrets.env was truncated before it was rewritten,
so a full disk would have left every kids-* unit an empty file; it is written
beside and renamed. A camera password changed with `genkan-cameras add` lost
to the one the dashboard started with, so pan, tilt and the motion watch went
on trying the old one (and could lock the camera's account); the file now
wins. Grid stills were fetched afresh for every phone every 10 seconds with no
timeout; one fetch per camera now serves everyone for 8 seconds, and a camera
that does not answer gives up after 8. A phone key of the right shape but off
the curve was accepted and then failed every alert with a stack trace; it is
refused at sign-up, and nothing in the sender can throw. Removing a phone's
route left its sign-up (the card still said "Signed up"), a phone's route
could be given a web address, and a sign-up made with an old VAPID key was
reused for ever; all three are closed.

Not changed, because it is a decision and not a bug: every page hands its
visitor the control token, so the tailnet is the whole boundary, for alerts as
for controls (docs/NOTIFICATIONS.md says so). Sharing the dashboard with anyone
needs per-person identity first. cameras-test 108, webpush-test 26,
notify-api-test 20; every new check fails on the code before it.

### The camera watch and the bark listener, after a review (2026-11-17)

A third review found no injection path and nothing that weakens the firewall,
but six real faults. The camera watch keyed "said today" on the UTC date while
the firewall's sets keep an entry a day from its last packet, so everything
still in them was alerted a second time at UTC midnight (13:00 here); a key
now carries the time it was said and is said again only 24 hours later. It
also marked an alert as said before the database took it, so a blip lost it;
alert() now reports whether the insert worked, and the key is kept only then.
A camera sweeping one machine's high UDP ports counted as one peer and stayed
quiet, and could fill cam_p2p so no later peer was ever counted; more than
CAM_P2P_PORTS (64) ports on one machine in a day is now its own urgent alert
(the live camera used 6 and 4 on its two peers). camname got a hard timeout.
The bark listener gave times in UTC (the slim image has no zone; compose now
mounts the box's), ignored docker stop while listening (a lambda whose list
was truthy, so sys.exit never ran), and was started only if a camera already
had bark alerts on, so switching them on later started nothing; it now comes
up with the hub whenever it has a database login, and idles. firewall-test
86, container-test 37, barkwatch-test 20; each new check fails on the old code.

### Alarm and crying alerts (2026-11-17)

Tim asked for the house alarm, a car alarm, and the puppy screaming with a paw
caught in slatted furniture. Both come from the bark listener's existing
YAMNet scores, so no new model, container or connection to the camera.

- **Seconds, not minutes.** Barking waits for minutes in a row because a dog
  barking at the postman is not news. An alarm or a hurt puppy is, so these
  count seconds: 10 of the last 20 for an alarm, 6 of the last 15 for crying.
  Both are urgent by default, so they come through quiet hours.
- **Any alarm counts.** Siren, alarm, car alarm, smoke and fire alarm, and the
  emergency-vehicle sirens, because a house alarm's wail is often scored as
  one. Tim was explicit that the neighbour's car alarm is fine to hear about.
  On ESC-50, sirens scored on 163 of 200 seconds and car horns on 13 scattered
  ones, which ten-in-twenty does not let through. Alarm clocks count too.
- **Crying is a dog that is not barking.** YAMNet's own "Whimper (dog)" and
  "Howl" stayed under 0.15 on a real puppy crying; "Dog" scored up to 0.74
  with "Bark" and "Bow-wow" low, the opposite of barking. So a crying second
  is Dog with Bark and Bow-wow under a third of it, or a clear whimper or
  howl. The default was first set at 5 in 15; the measured crate whining
  reached exactly 5 (seconds 22 to 36), so it is 6. Validated on one puppy
  recording only, and docs/CAMERAS.md says so.
- **The same names.** The listener keeps the name genkan-barkwatch and the
  role kids_bark: renaming them would touch every box for no gain.
  barkwatch-test 32 (12 new, including a siren through a stand-in camera and
  the hub raising one urgent alarm and the barking dog raising neither).
