# The kids' portal: the family server's front door

**Status: partly built, and this page says which part.** The portal exists, is
in daily use, and already does more than most people realise. What is new here
is the framing (this is the front door of a family server, not a lock screen),
plus PIN identity and a child's own trends, both of which landed on 2026-09-09.
The table in section 9 is the one place to check what is real.

Read `LEARN-TO-EARN.md` for the quizzes and the economics, `docs/LEARNING.md`
for the e-learning plan and the AI tutors, and `DECISIONS.md` for why the
blocking rules are the shape they are.

## 1. What this is meant to become

Genkan started as a filter and a clock. The portal started as the page a child
hits when the clock runs out: a door instead of a wall.

That is backwards, and it is the thing this document is written to change. The
portal should be the place a child goes **on purpose**, every day, because
that is where their stuff is:

- what they have done today and this week, in their own words and their own
  numbers
- quizzes they can do before they run out, not only after
- the Learning home: their year, their subjects, what they have read and passed
- later: an AI tutor that knows what they found hard, a typing tutor, a
  programming shelf, and whatever else the project's contributors build

Being cut off should be the least interesting thing that happens there.

The name for what that becomes is a **family server**. Not a parental control
panel with a child-facing skin, but a small service that belongs to the
household and serves the children in it: their learning, their record, their
time, and eventually their tools. Genkan happens to also be the thing that
polices the network, and the portal happens to be reachable when everything
else is not, which is a useful accident and not the point.

## 2. What already works, today, that nobody is using

This is the most immediately valuable part of this page.

**The portal is not only a captive portal.** It listens on the island gateway
on port 80 and the firewall accepts that from any device on `kids0`, blocked or
not. Any child on the Nero network can open it at any time and it answers in
under ten milliseconds:

```
http://genkan.home/           the hub: time left, quizzes, jobs, bedtime
http://genkan.home/learn      the Learning home, by year and subject
http://genkan.home/study/<bank>   Read up: every question, answer, explanation
```

So a child can already **bank minutes before they run out**. They do not have
to be cut off first. The only reason nobody does it is that nobody was told
the address, which is a documentation failure rather than a missing feature.

The Read up pages have no cooldown and no cap, because reading earns nothing
and should never be rationed.

## 3. The address

Three names resolve to the island gateway, served by AdGuard as DNS rewrites.
Nothing outside the house can reach any of them.

| Name | For |
|---|---|
| `genkan.home` | the short one, for children to type and bookmark |
| `portal.genkan.home` | an explicit alias, same page |
| `home.genkan.nz` | the future-proof one, see TLS below |
| `192.168.60.1` | always works, needs no DNS at all |

`genkan.nz` itself is untouched and still resolves to the public site, so the
marketing page and the demos keep working from inside the house. This is
ordinary split-horizon DNS: the same name can mean something different inside
a network it belongs to.

### Why not a single bare `genkan`

A single-label name is a trap. Browsers treat a word with no dot as a search
term, so a child typing `genkan` gets a search engine, and you have to teach
them to type `http://genkan/` with the scheme, which defeats the point. A
single-label name can also never hold a publicly trusted certificate, so it
would have to be abandoned the day TLS arrives.

## 4. TLS, honestly

The preference is HTTPS with no browser warning. That is the right instinct:
warnings that people are trained to click through are worse than no warning at
all, and a PIN typed over plain HTTP on a network the whole family shares is
not nothing.

There are three ways to get there and only one of them is good.

### Self-signed: do not

The usual answer is a self-signed certificate and "the kids can just tap
through the warning". On an iPad that is true and ugly: Safari shows *This
Connection Is Not Private*, and the child has to tap Show Details, then visit
this website, then confirm, and it comes back periodically.

On a **managed Chromebook it may not work at all.** An enterprise-enrolled
device (which is what a school-issued Chromebook is) commonly has the
`SSLErrorOverrideAllowed` policy set to false, and when it is, Chrome shows the
interstitial with **no proceed button**. There is nothing to tap through. One
of the children in this household is on exactly such a device, which settles
it: self-signed would make the portal unreachable on a main device, and the
failure would look like Genkan being broken.

Installing a private CA on every device solves the warning and creates a bigger
problem: a certificate authority trusted by a child's device is a permanent,
high-value credential sitting on the machine you least control, and on a
managed Chromebook you probably cannot install it anyway.

### A real certificate on a name we own: the right answer

`home.genkan.nz` is a name this household controls, on a domain already hosted
at Cloudflare. A certificate for it can be issued by Let's Encrypt over
**DNS-01**, which proves control by writing a TXT record and needs no inbound
connection to the house at all. The certificate is genuinely trusted by every
browser, so there is no warning, nothing to install on any device, and managed
devices are fine.

The one cost worth stating: issuing a public certificate publishes the name in
Certificate Transparency logs, so `home.genkan.nz` becomes publicly known as a
name (not an address, and not reachable). For a domain that already advertises
the project, that is close to free.

This is why `home.genkan.nz` exists as a name today, on plain HTTP. **The URL
does not change when TLS lands.** Children bookmark it once.

### The trap: do not put a TLS listener on :443 of the gateway

This one is specific to Genkan and easy to get wrong.

When a child is cut off, AdGuard answers **every** name they look up with the
gateway's address, which is how the portal appears whatever they open. A
listener on `192.168.60.1:443` would therefore be asked to serve TLS for
`roblox.com`, `youtube.com` and everything else, and would answer every one of
them with a certificate for `home.genkan.nz`. The child gets a stream of
certificate errors instead of a portal, which is worse than what happens now.

What happens now is deliberate: `:443` on the gateway sends an instant TCP
reset. The reset is what makes a blocked device fail fast and pop its
captive-portal page in milliseconds instead of retransmitting for two minutes
(`DECISIONS.md`, and the `refused` check in `test/firewall-test.sh`). Do not
weaken it.

So TLS has to live somewhere that is not `192.168.60.1:443`. Two options, in
order of preference:

1. **A second address on `kids0`,** for example `192.168.60.3`, dedicated to
   the portal. `:443` there is free, `:443` on `.1` keeps rejecting, and the
   hostname resolves to the new address. Costs one firewall rule and one
   address.
2. **A non-standard port,** `https://home.genkan.nz:8443/`. Cheapest to build,
   but a port number in a URL is exactly the sort of thing a nine year old
   gets wrong.

Neither is built. Plain HTTP on `genkan.home` is what runs today.

## 5. Who the child is

### Today: the device

The portal identifies a child by the source address of the request, matched
against `devices.reserved_ip` (`whoIs()` in `dashboard/portal.mjs`). If the
device is not one we know, the portal says so and offers nothing.

This is a genuinely good property and it is why earning cannot be gamed: a
POST that would credit minutes is refused unless the device really belongs to
that child. A sibling on a borrowed phone can look, but cannot earn.

Its limits are equally real. A shared family iPad belongs to whoever is
holding it. A child on a new device is nobody. And "you are whatever you are
holding" is not an identity, which matters a lot more once the portal holds a
tutor conversation and a learning record rather than just a clock.

### Also: a PIN

**Built.** `genkan pin set <kid> <pin>` gives a child a PIN. They sign in, and from then on the portal knows who
they are regardless of the device.

The rule that must not be lost when this lands:

> **A PIN proves who is asking. It does not prove whose device this is. Earning
> still requires the device to belong to the child.**

Siblings learn each other's PINs. That is not a hypothetical, it is what
siblings do. If a PIN alone could earn, the first thing that happens is one
child farming minutes onto another's account, or spending them. So a PIN
session unlocks **reading your own record** anywhere, and earning stays bound
to the device, exactly as it is now. A household that wants to relax that can,
with `genkan pin earn on` (and `off` to undo it), but it is not the default.
(The switch, `portal_settings.pin_may_earn`, was described from 2026-09-09
and read by nothing until 2026-10-20, so setting it did nothing.)

PINs are stored as a salted digest, never as a number, because a child with
database access is precisely the adversary this is aimed at. The existing
`children.claim_pin` (`config/db/schema-claim.sql`) already works this way and
is the pattern to follow.

Wrong PINs are limited to ten per address per fifteen minutes, and sign-ins
from one address are taken one at a time so that guesses sent all at once
cannot slip past the count (until 2026-10-15 they could: thirty parallel
guesses got fourteen checked). `test/portal-test.sh` proves that, the
device rule above, and that `?kid=` names nobody without the dashboard's
preview token, including while a parent is previewing at the same moment.

Two limits, stated plainly. The count is per address, so a device that keeps
changing its MAC, and so its address, gets ten more guesses each time; there
is no cap per child, because a cap per child would let a sibling lock you out
on purpose. And the salted digest stops a PIN being read straight out of the
database, but a PIN is four to eight digits, so anyone who can read the
`children` table can try every one of them in well under a second. The digest
is a speed bump, not a lock: what actually protects a PIN is that a child
cannot read the database.

## 6. What a child should see

The portal knows a great deal about a child and shows them almost none of it.
The privacy charter (P11) already promises a child their own data. This is
what that means concretely, and all of it is already in the database:

- **Today.** Minutes used and left, and where they went: gaming, video, social,
  other. From `category_usage`, which the meter writes every minute.
- **This week.** The same, per day, as a chart they can read at a glance.
- **What they earned.** Quiz passes and jobs, from `time_events`.
- **What they have learned.** Banks passed, study pages read, per subject, from
  `quiz_rounds` and `quiz_study_visits`.

Two rules for that page, both of which the house board already follows
(`docs/GAMIFICATION.md`):

1. **It is their data, not a scoreboard.** A child sees their own numbers. They
   do not see a sibling's, and nothing ranks them against anyone.
2. **It explains, it does not scold.** "You have used 30 of your 90 minutes"
   is information. "You have wasted your morning" is a parent's job, and a
   machine doing it badly is worse than a machine not doing it.

## 7. The parent's dashboard stays off the island

The suggestion was `https://genkan/` for the parent, with authentication, so it
is reachable without the tailnet. The recommendation is **do not do this**, and
the reason is the whole architecture.

The dashboard can grant unlimited time, lift any block, change any filter level
and read every child's history. Today it is not reachable from the kids'
network at all: it binds the tailnet on the **host**, outside the island, and
the island physically cannot route there. That is not a password, it is an
absence of a path, and it is the single strongest control in the system.

Putting it on the island behind a login converts that into "a child must not
guess a password, steal a session cookie, or find one bug in a login form". A
child with unlimited time is the highest-value prize in the house and they have
years of evenings to work on it. The privacy charter's own reasoning about
device claiming applies here twice over: unlimited time was exactly the prize
worth lying for.

So: **Tailscale stays the way in.** It is already installed, it is free for a
family, the app is on the phone, and it works from anywhere in the world
without opening a single port. If the friction is real, the fixes that do not
weaken anything are:

- a home screen bookmark to the tailnet URL, so it is one tap
- `tools/enable-https.sh`, which already gets a real Tailscale certificate so
  the dashboard has no warning either
- a read-only view on the island later, if a parent genuinely wants to glance
  at the house from a kid's device, built as a separate service with no write
  path at all rather than as the dashboard with a login on it

## 8. Room to grow: the platform seam

`docs/LEARNING.md` sets out where this goes: AI tutors that run in the house,
school notes as packages, and a plugin ecosystem so the shelf grows without
the core growing. Typing tutors and a programming shelf belong to that same
seam.

None of it is built. What matters now is that the portal is shaped so it can
hold it:

- **One identity per child**, not per device, so a tutor conversation and a
  learning record belong to a person. That is section 5, and it is the reason
  PIN comes before anything else on this list.
- **One page per child that is theirs,** so new things have somewhere to
  appear rather than needing a new address each time.
- **Content as data, not as code.** Quiz banks already work this way: files or
  database rows, validated as hostile input (`tools/validate-quizzes.mjs`,
  `bin/genkan-pack`). Anything a contributor adds should arrive the same way.
- **Nothing leaves the house without a parent turning it on.** The charter
  promise that governs tutors governs every future shelf too.

The order that makes sense: identity, then the child's own record, then the
Learning home deepens, then tutors. Each one is useful on its own, which is
the test of whether the order is right.

## 9. What is built, and what is not

| | |
|---|---|
| Portal reachable on the island whenever a child wants it, not only when cut off | **built**, and now documented |
| `genkan.home`, `portal.genkan.home`, `home.genkan.nz` resolve to the portal | **built** |
| Quizzes that credit minutes, graded on the box | built, `LEARN-TO-EARN.md` |
| Read up study pages, no cooldown, no cap | built |
| The Learning home at `/learn`, by year and subject | built |
| Badges, and a house board that is not a leaderboard | built, board off by default |
| Identity by device | built |
| A child's PIN sign-in, rate limited, PIN cannot earn | **built**, `genkan pin` |
| A child's own time and trends page at `/me` | **built** |
| A child suggesting a goal on `/me`, decided by a parent | **built**: own device only (a PIN session only where the household lets a PIN earn), three a day, nothing changes until a parent says yes |
| HTTPS with a trusted certificate | **not built**, section 4 says how |
| A second island address for the TLS listener | not built |
| AI tutor a child can open | not built, `docs/LEARNING.md` |
| Typing tutor, programming shelf | not built, not designed |
| A plugin ecosystem | not built, `docs/COMMUNITY.md` has the registry thinking |
| Parent dashboard on the island | **deliberately not built**, section 7 |
