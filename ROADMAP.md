# Roadmap, and where you could help

Genkan is not a monitoring product. It is a **regulator and a teacher**: it
helps a family agree how much is enough, makes the boundary hold without an
argument every night, and lets kids earn their way back through learning
rather than pleading. Every feature below should be judged against that. If
something would make a parent feel like a watcher rather than a parent, it does
not belong here.

This document is deliberately honest about what is built, what is half built,
and what is only an idea, because the fastest way to get help is to say where
the holes are.

---

## Built and in daily use

- Containerised gateway with proven isolation (a bad rule cannot reach the
  host, the main LAN or a VPN, and there is a packet-level test that proves it)
- Per-child age tiers, per-category control (gaming, video, social) via DNS
- Per-category active-time metering with daily budgets, and per-category grants.
  Downloads are split out from gaming, counted and deliberately never charged
- A seeded domain map: 232 category domains and 64 services over 163
  domains (counted from a fresh load, 2026-10-20), so a fresh install meters
  something on day one
- Per-service byte accounting (YouTube, Netflix, Roblox and friends), measured
  from real firewall counters rather than guessed from lookups
- Learn to earn: over 40 quiz banks and more than 2,000 questions, NZ Years 1
  to 3 through NCEA across every learning area, plus the UK, the US, Australia,
  Canada and Ireland, every question carrying an explanation and a difficulty.
  Server-side grading, cooldowns, daily caps and a perfect-round
  bonus, all of them settings rather than constants, per household and per child
- A difficulty ramp: every question rated 1 to 5, every round built easy to hard
  and adapted to that child's recent form, always opening on warm-ups and always
  passable
- A study page per bank ("Read up"): every question, its answer and its
  explanation, with no cooldown and no cap because reading earns nothing
- A reading list that survives a total cut: about 50 reference sites a child
  can still reach when they are out of time, kept in a scope of its own so
  trimming it can never trim the safety net
- A parent can write and edit their own quiz banks in the dashboard, stored in
  the database so a software update cannot delete them, and see each bank's pass
  rate and its worst questions
- Badges: personal milestones, and a house board that is deliberately not a
  leaderboard. Off by default
- Chore claims with parent approval
- Captive portal that explains, and a warm "come and talk to me" page for the
  serious categories
- Device discovery and classification (personal, smart home, unrestricted
  appliance, infrastructure), so pausing the kids never darkens a camera, a door
  lock or the media server. Presence is read from the gateway's neighbour table,
  so "online" means on the wire rather than holding a lease
- Tor and darknet blocking with a daily relay refresh, and one `tor` alert per
  child per day when a device tries the Tor relays directly (`genkan-alerts`
  reads the firewall's `tor_dev` counters)
- Device claiming: a device nobody owns gets DNS, the portal and the safety net
  and nothing else, and a child's own claim grants nothing until a parent
  confirms it. Off by default, with an observe mode
- Safety net: NZ youth help lines stay reachable through any block
- Analytics dashboard: tonight, live traffic, family, week, trends, learn to
  earn, devices, per kid, and the health of the box itself
- A speed test on the island, measuring the wifi leg and the internet leg
  separately, proxied into the dashboard at `/speed`
- Two public demos running the real code against an invented household:
  `demo.genkan.nz` and `quiz-demo.genkan.nz`
- 34 test suites (`ls test/*-test.sh`; docs/CLI.md lists each with its count),
  among them one that loads every schema file into an empty database, and
  again over a household, because a fresh install and a reload were the things
  nothing tested; one that proves a Friday night, a morning restore and a
  restart mid-bedtime without waiting for any of them; and a browser suite,
  `test/e2e-test.sh`, which drives Chromium through a child earning time and
  a parent pressing the buttons (first run 2026-10-20, 68 checks)
- The Learning home (`/learn`): the shelf laid out by school year and subject,
  what the child has done in each bank, one "next up", and a practice round of
  the questions they missed that earns nothing. The child's year comes from a
  note on the Family page ("Year 7"), or from their age, and the page says
  which
- A child's own page (`/me`): today, the week, this week's goals with the same
  numbers and words as the parent's page, and what they earned. Nobody else's
  record, and no comparison. A child can also suggest a goal there, from their
  own device, three a day at most; it changes nothing until a parent says yes
  on the dashboard's Home page, like a chore claim
- Social metering: a minute active on any social service is one social minute
  (the per-service meter), so the social limit on the Family page can actually
  be reached
- Household bug bounty
- A private camera hub (`docs/CAMERAS.md`): live view through the box, pan
  and tilt, saved positions, several cameras with names and a switcher, motion
  alerts from the camera's own detection and bark alerts from its sound,
  recording on motion to a disk of your choosing with Tapo-style playback, and
  an optional cloud copy encrypted on the box into a bucket in your own name.
  The firewall lets only the hub reach a camera and alerts on anything else.
  Built and tested on one TP-Link Tapo pan and tilt camera; recording was
  switched on 2026-11-17 and is not yet proven over weeks
- The dashboard as a phone app with push notifications (built 2026-11-17,
  waiting on a household's own key pair to go live)

## Half built, and honest about it

| Thing | State |
|---|---|
| Scheduled bedtimes | Built (2026-08-30). Per child, separate school-night and weekend times, a holiday window, tonight's extension, and a morning restore that lifts only what the schedule itself applied. What it cannot do: it does not know about a term calendar, and it cannot make a bedtime conditional on anything (homework done, who is home). |
| Voice assistant | Designed in detail (`voice/`), including the impersonation Easter egg. `voice/compose.yaml` runs the three off-the-shelf pieces (wake word, speech to text, speech), and `test/voice-images-test.sh` proves each starts and that the speech one speaks. The two pieces that make it Genkan's, speaker identification and the agent that acts, are not written, and no custom wake word has been trained. |
| Weekly digest delivery | Half of it: a Monday message over ntfy or a webhook that the digest is ready, with a summary that names nobody on a route set to carry detail (docs/NOTIFICATIONS.md). The timer ships disabled. The digest itself, with names and sites, is still only on the Week page and in `genkan-report`: sending it needs a private route kind, and email is not built. The design is a PROPOSED decision in DECISIONS.md ("Where the digest itself may go"), and it needs a change to the privacy charter first. |
| Social limits in a real house | Social minutes are counted (above), and the decision behind it is still marked PROPOSED in DECISIONS.md ("A social limit nothing could reach"). A child whose social limit was never reached will start reaching it the day this is deployed, which is a parent's call. |
| Household IoT policy | The model, the generator and 39 packet-level tests are real, and it is installed with its timer left disabled on purpose. It was also, until 2026-08-29, storing none of the vendor addresses it resolved, so every restricted device had an empty allowlist and was not restricted at all. Fixed, but nobody has yet run it enforcing for long enough to say what it breaks in an ordinary house. |
| Vendor cloud lists | `vendor_clouds` covers 24 brands (a fresh load, 2026-10-20). A device whose brand Genkan cannot identify is not restricted, and now says so on the dashboard. Adding a brand is a database row. |
| Paying for learning rather than recall | The reading list and the study pages mean a child can now genuinely go and learn before a round. Genkan still pays them exactly the same as a child who guessed well. The signals exist (`dns_log`, `quiz_study_visits`, `quiz_answers`, and the difficulty of every question served) and nothing prices any of them. `LEARN-TO-EARN.md` holds the open question. |
| Curriculum coverage | Over 40 banks is a real curriculum and it is not an even one. Every New Zealand learning area has at least one bank now, but depth varies: maths has one per year band and te reo Māori has two, of which the second (next steps) is a draft that needs a fluent speaker's read before a child learns from it, as does the new Pacific neighbours bank. Languages beyond te reo have nothing, and no country outside NZ, the UK, the US, Australia, Canada and Ireland is covered. It is also not validated against any syllabus document, and nobody should say otherwise. |
| Getting a bank into the dashboard | Typed in a question at a time, or imported whole from a JSON file on the Learn to earn page, checked by the file validator's rules and arriving as a draft. A database bank keeps its subject and school years, so an imported bank, a package and a bank typed in on the page are all filed by year on the Learning home. The note on why a bank has its years (`year_note`) can be written and changed on the page too (2026-10-21). |
| Device claiming in a real house | Off by default, with observe mode, packet-level checks in `test/firewall-test.sh` (an unclaimed device loses the internet and keeps the safety net, and claiming gives it back) and the reasoning written up. Nobody has yet run it enforcing for a month in a house full of guests, so what it costs in day-to-day annoyance is genuinely unknown. |
| The Learning home's year | Built (above), but a child has no year of their own in the database: it is read from a free-text note ("Year 7") or worked out from age, which is right for most children and a year out for some. `docs/LEARNING.md` has the rest of the plan for the Learning home, most of it not built. |
| Camera hub beyond one Tapo | Only one camera model has been through it. Other ONVIF and RTSP cameras should work for live view and recording; their motion events, pan and tilt and presets are untested. Recording is 720p only (2K would mean a second connection to the camera all day). |
| Talking through a camera, and calling | Not built. A Tapo does it over its own protocol, which needs the owner's TP-Link cloud password on the box and a firewall opening the hub does not have today. |
| Sharing a camera with someone else | Not built, and not decided. The proposal: people with chosen cameras, live or clips or alerts, inside a schedule or "for the next two hours", over the tailnet first, and a public share address behind Cloudflare Access only later. It needs the dashboard to know who is asking first: today every page hands its visitor the control token, so anyone given the tailnet gets every control and can sign up for alerts. Exposing cameras to the open internet is the thing to be most careful about in this whole project. |
| Clips at rest | A clip on the recording disk is plain video. The cloud copy is encrypted; the local one is not, so whoever takes the disk can watch it. Encrypting the local copy the same way is a small change, not yet made. |
| AI tutoring | A runbook only (`docs/runbooks/ai-tutor.md`): a parent hands it to their own agent, which reads the household database read-only and keeps a plain text profile per child. Nothing a child can open from the portal. The built-in tutor is designed in `docs/LEARNING.md` and not built. |

---

## Good places to start

These are real gaps, sized roughly, and each is genuinely useful.

### Small, self contained

- **Quiz banks.** Still the highest value contribution in the project and it
  needs no networking knowledge at all. Plain JSON, see
  `portal/quizzes/FORMAT.md` and the explanation-writing guidance in
  `CONTRIBUTING.md`. The gaps are the point now that there are over 40 banks:
  depth in te reo Māori, languages beyond it, and anything outside the six
  countries covered.
- **Curriculum for your country.** New Zealand, the UK, the United States,
  Australia, Canada and Ireland have banks. India, South Africa, Singapore and
  everywhere else do not. `docs/runbooks/curriculum-generation.md` is written to
  be handed to your own AI agent: the runbook does the research, you check every
  answer.
- **Add to the reading list.** Around 40 sites, and the rule that keeps it
  useful is that it stays dull. `docs/READING-LIST.md` has the five tests and
  the well-known school sites that failed them, which is the part worth reading
  before you propose one.
- **Translations.** The kid-facing portal is the part that matters most.
- **Vendor detection.** `bin/genkan-classify` guesses what a device is from its
  hostname and MAC. Add the devices your house has.
- **Service definitions.** `config/db/schema-services.sql` maps domains to
  services. Regional streaming services are entirely missing.

### Medium

- **Digest delivery.** The "it is ready" message is built and goes by
  `genkan-notify`'s routes (ntfy and webhook). Still wanted: a private route
  kind (email, Matrix, Signal) that may carry the digest itself, names and all,
  because a push notification never may. Add it as a kind in `genkan-notify`,
  not a hardcoded sender. Designed, not built: docs/NOTIFICATIONS.md and the
  PROPOSED decision "Where the digest itself may go" (email first, then
  Matrix; Signal not proposed).
- **Price learning, not just answers.** The first pass of a bank worth more than
  the tenth, a round worth more when the child was reading about it first, a
  question they used to get wrong worth a premium. Each is a small change and
  each one is a rule a clever kid will try to optimise, so read the risk section
  in `LEARN-TO-EARN.md` before building one. Designed, not built:
  research/price-learning-2026-10.md and the PROPOSED decision "Paying for
  learning, not just recall".
- **More platform guides.** OpenWrt, Proxmox, NixOS, TrueNAS, a Synology.

### Larger

- **The voice assistant** (`voice/`). Local wake word, local speech to text,
  speaker identification, and a phone notification for every voice-granted
  action. The design is written; the implementation is not.
- **Home automation.** The gateway already knows every smart device in the
  house. Home Assistant integration is an obvious neighbour.
- **A second AP topology.** Running the kids' network on a laptop's own WiFi
  via hostapd, which also makes the laptop's battery a free UPS for the family
  gateway. The thinking, including which chipsets can actually do AP mode, is
  in docs/HARDWARE.md under "Serving the kids' wifi straight from the box".
  Never tested on real hardware yet.
- **Per-app control on the device.** The network cannot see inside apps. A
  consenting companion app could, and would need to be as privacy-respecting as
  the rest of this.
- **A content registry.** Quiz packages exist and install cleanly; nothing
  else does, and there is nowhere to find one except this repo. The design in
  `docs/COMMUNITY.md` proposes a public, git-backed registry of signed static
  files (never a database we run), four more package kinds (reading-list
  rules, filter rule sets and tier presets, bedtime presets, and project
  modules such as a model boat with steps a parent signs off), and `genkan
  pack search|info|install|update|remove`. Every line of it is labelled
  proposed, and the table at the end of that page says which is built. The
  index repo and the signing are the first pieces to build, because the
  kinds are worth little without a place to put them.
- **School notes as a package.** A school hands over the notes it already
  gives out, per year and subject, as plain text; a named teacher reads the
  finished package and puts their name on it; families install it like any
  other package, or point at a registry the school runs itself. The school
  gets its notes in front of its families and no data about any child, not
  even a count, because the charter's P6 bans a school integration that
  reports a child and this does not weaken it. Not built: there is no
  `notes` package kind and no school has been approached.
  `docs/LEARNING.md`, section 3.
- **AI tutors that stay in the house.** A tutor a child can open from the
  Learning home, running on the family's box, sending only the question at
  hand plus the minimum context for a lesson to one model the parent chose.
  In order: bring-your-own-key for Anthropic, OpenAI and Google, with a
  spending limit at the provider as a setup step; a local model through
  Ollama for a household that wants nothing to leave at all; and, possibly
  and much later, a hosted token option at cost plus a small published
  margin for a family with no API account, never required. Off by default,
  behind a rules page a parent reads, every request stored on the box where
  the parent can read it, and the tutor never marks, credits or blocks. It
  cannot be built before the privacy charter is changed in the open, and the
  proposed wording is in `docs/LEARNING.md`, section 6. Nothing is built.
- **Anything social between houses.** Friends, sharing a bank, saying well
  done on a finished project. Roadmap only, not designed, opt-in per child and
  per friend if it ever exists, house to house and never through a server we
  run. A leaderboard between houses inherits every reason the house board is
  not one (`docs/GAMIFICATION.md`), with strangers' children as the audience.
  `docs/LEARNING.md`, section 5.

---

## Things we will not do

Worth stating plainly, because they get requested.

- **TLS interception.** Reading the content of encrypted traffic would mean
  installing a certificate on every device and breaking app security. It is
  also the line between regulating and spying. No.
- **Uploading anything anywhere.** No telemetry, no crash reports, no
  "anonymous usage statistics". The moment this project holds a copy of
  anyone's browsing, it has become the thing it exists to avoid.
- **Covert monitoring features.** Hidden logging, stealth mode, reading
  messages. If a feature only works when the kid does not know about it, it is
  the wrong feature. Tell them the network is filtered. It works better anyway.
- **A paid tier, or a cloud service.** There is nothing to buy and nothing to
  subscribe to. One honest note: `docs/LEARNING.md` raises a hosted token
  option for the AI tutor, for a family with no API account of their own. If
  it is ever offered it would sell model compute at a published price and
  margin, carry nothing about a household, and never be required, and this
  line and the charter's P10 would have to be rewritten in the open first.
  It is not built and not decided.

## How to help

Open an issue and say hello, or just send a pull request. See CONTRIBUTING.md
for what a change must not weaken (the four safety properties), and SECURITY.md
if you found a way around the filter rather than a bug in it.

If you are a parent who got this running, the most useful thing you can do is
tell us where it was annoying, and what your kids did to get around it.

## Half an hour, and most of it the agent's

The target for a first install is thirty minutes of a parent's attention on
hardware they already have, not an afternoon. Today it is closer to a couple
of hours, and the honest list of where that time goes, in order of how much
each is worth fixing:

1. **The access point, twelve clicks in a web interface.** Removed entirely
   by a pre-configured unit (see below), and reducible for the common models
   by a scripted path: the box can put itself on the router's own network
   before the island starts, so the agent can drive it. It must recognise the
   firmware before touching anything rather than guess.
   `genkan ap-check` (built) already proves the result either way.
2. **Flashing the OS and the first boot.** A prepared image with Docker and
   Genkan already on it would halve this. It also brings a build pipeline and
   a security update story with it, which is why it is not started.
3. **Telling Genkan which network port is which.** Discoverable rather than
   asked: the uplink is the one with a default route, the island leg is the
   one with a cable and no route. `config.env` could be written for the
   parent instead of by them.
4. **One command instead of six.** `genkan setup` walking discovery, deploy
   and the checks, with the existing prompts as the words it says.

None of this is built beyond `genkan ap-check`. The order above is the order
of value, not the order of difficulty.

## Donated access points

Proposed, not built. Old routers sit in drawers all over the country, and the
access point is both the second thing everybody gets wrong and a cost that
stops people trying at all. A unit somebody donates, that we factory reset
and pre-configure (DHCP off, a fixed island address, a unique admin password
on a sticker), arrives ready to plug into a yellow port with nothing to
configure. That is the largest single saving in the list above, and it keeps
working hardware out of landfill.

Things that have to be true before this is more than a nice idea:

- **The donor's privacy comes first.** A used router carries their wifi
  password, possibly their broadband credentials, and their ISP's remote
  management settings. A documented factory reset and verification is the
  first step of intake, and the process must be written down before the first
  unit is accepted.
- **Every unit gets its own admin password.** A fleet shipped with one known
  password is a fleet with one known way in.
- **Second-hand electrical goods, sent by post, in New Zealand.** Sold as
  seen, and think hard about power supplies before including them.
- **It does not scale, and that is fine.** This is a community gesture with a
  good story for schools, not a supply chain.
