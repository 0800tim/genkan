# Notifications to a parent's phone

Genkan already knows the things a parent needs to hear. A device nobody has
claimed joining the network. A household camera that is not as restricted as the
policy says. A Tor or self-harm signal. A child out of time. Until this layer,
every one of them sat on a dashboard, which meant a parent could learn on
Saturday that something concerning happened on Wednesday.

**Status: two routes built and tested, two documented and refused.** ntfy and a
webhook ship, with tests. Email and a first-class Home Assistant route do not,
and `genkan-notify` refuses to create them rather than accepting a route that
would quietly never send anything. The extension points are at the end of this
file. Nothing here is on until a household adds a route: a fresh install sends
nothing to anybody, and `test/schema-test.sh` proves it.

## The constraint that shapes all of it

**Genkan has no telemetry, talks to no cloud, and that stays true.** So a
notification is never "we send your child's activity to a service". It is the
household's own box POSTing a short message the household worded, to an address
the household typed in, over a route the household controls and can delete.

Nothing in this layer calls a vendor. There is no Genkan server, no account, no
opt-out to find. If you add no route, nothing is ever sent anywhere, and the
worker says so every time it runs.

## What lands on a phone, and why it says so little

A push notification is read out of context. It arrives on a lock screen, in a
queue at the supermarket, possibly in front of the child it is about, possibly
in front of somebody reading over a shoulder. So the rule is:

> **The notification says that something needs a parent's eyes and where to
> look. The detail stays on the dashboard, at home, on the private network.**

The wording lives in the database, in `notify_wording`, as data rather than as
string literals in a script. Three reasons: a household can change it without
editing code, a reviewer can read the whole set in one query, and the two rules
that matter are enforced by columns rather than by remembering.

| column | means |
|---|---|
| `name_ok` | may this message name a child? |
| `detail_ok` | may it carry the alert's own text, which can contain a domain? |

Both are **false** for every sensitive category, and a route's `include_detail`
can only widen as far as `detail_ok` already allows. So no route setting, and no
mistake in the worker, can put a child's name or a child's browsing on a lock
screen for the categories where that would be wrong.

### The self-harm alert

This is the one the whole design is bent around. `docs/tor-and-safety.md` sets
the tone rules for the portal, and they apply doubly here, because a portal page
is read by one child in one room and a notification is read wherever the phone
happens to be.

> **Genkan: worth a quiet check in**
>
> One thing today needs your eyes, and it is a care thing, not a trouble thing.
> The detail is on the Genkan dashboard at home. Read it somewhere private.

Every word of that is a decision:

- **No child's name.** A notification that says a named child looked at
  something is an accusation on a lock screen, in front of whoever is standing
  there. The parent knows which children live in the house; the dashboard says
  which one.
- **No site, and not even the category.** "Self-harm" on a lock screen tells a
  passer-by, a sibling or the child themselves something that is theirs to tell.
  It also freezes a parent in public with nothing they can do about it.
- **"A care thing, not a trouble thing."** The response to this signal is a
  conversation, never a punishment. The message that starts the parent's evening
  should start it in the right register, because the first ten seconds of the
  conversation are set by the first thing the parent read.
- **"Read it somewhere private."** The one instruction that matters. It is the
  notification telling the parent not to open the dashboard on the bus.
- **Priority 5**, the highest ntfy offers, so it shows on a phone in
  do-not-disturb. Two other categories share it, both about the box rather
  than a child: `segment` (a second router on the kids' wire, which can take
  down the house network too) and `watch` (something has been broken for ten
  minutes). Note that a child with a laptop can raise `segment` on purpose, at
  most once an hour, by running a DHCP server; the alert names the address it
  came from, which is the address in the packet and so the sender's choice
  (security review 2026-10-17). Whether `segment` should stay at 5 is a
  PROPOSED decision in DECISIONS.md.

The blocked-road categories (`tor`, `darknet`, `drugs`, `extreme`) read
"Genkan: worth a conversation tonight ... It was blocked. Nobody is in trouble."
Same reasoning: `docs/tor-and-safety.md` is explicit that a kid bouncing off the
Tor block is not automatically in trouble, so the message that reaches a parent
must not read as a charge.

The routine ones are allowed to say what they are, because none of them is
about a child's private business:

> **Genkan: a device nobody has claimed joined the network**
> 12 devices nobody has claimed joined the network. They have limited access
> until somebody names them.

A category with no wording row at all falls back to "Genkan: something needs a
look", which names nobody and quotes nothing. That direction is deliberate: a
new alert type is never assumed harmless enough to quote.

### The weekly digest

The digest on the Week page (and `genkan-report`) names each child and lists
the sites they used and anything worth a chat, which is everything this page
keeps off a lock screen. So it is not sent. What is sent is that it is ready:

> **Genkan: last week**
> Last week's digest is ready on the Week page of the dashboard at home: a few
> things to talk about together.

On a route set to carry detail (`--detail yes`), a summary with no names and
no sites is added, at most 160 characters:

> (Mon 5 Oct to Sun 11 Oct: 3 children, 21h 40m online, 9 quizzes passed,
> 4 jobs done, 2 alerts about them.)

`genkan-notify digest` writes one `weekly-digest` alert for last week, and
`genkan-notify run` delivers it like any other: the household's routes, quiet
hours, the rate limits, never twice, and the 12-hour horizon, so a box that
was off on Monday does not send it on Thursday. `digest_runs` holds one row
per week, and the alert is written only when that row is new, so the timer
can run as often as it likes. It is `warn` rather than `info` for two reasons:
a new route listens from `warn` up, and an `info` digest would be folded into
"3 things need a look" whenever something routine was waiting as well.

**Off by default.** `kids-weekly-digest.timer` is installed and not enabled:

    sudo systemctl enable --now kids-weekly-digest.timer

Not built: sending the digest itself to a private place (an email to a
parent, say). That needs a route kind that is private by design, and email is
still a documented extension point.

## The four promises

**Never the same thing twice.** `notify_sent` has `UNIQUE (route_id, alert_id)`.
That constraint is the mechanism, not the code around it: two overlapping runs
cannot both send the same alert, because the second INSERT loses. A duplicate
safety alert at 2am is how a parent learns to ignore them.

**One buzz, not twelve.** Two levels of collapsing, and the line between them is
severity, because that is the line between a signal and a chore.

- Alerts are grouped **by category**, so twelve unknown devices joining at once
  is one message that says "12 devices", never twelve messages.
- **Urgent and warn** groups each get their own message with their own words. A
  safety signal buried inside "4 things need a look" is a safety signal nobody
  reads.
- **Info** is the routine pile. One info category keeps its own words; two or
  more collapse into a single summary message, because none of them is worth a
  second buzz.

**Quiet by default about the routine.** A new route defaults to `warn`, so a job
waiting for approval never fires. Quiet hours hold everything ordinary until
morning; urgent still goes through, unless a household turns that off, and the
setting says plainly what turning it off means. Per route there is also a
minimum gap between messages (45s), an hourly cap (6 ordinary, 12 urgent), and a
horizon: an alert older than 12 hours when a route first sees it is retired
unsent, so restoring a backup or adding a route on a Saturday cannot fire a week
of history at somebody's phone.

**Fail silently to the parent, loudly to the log, and never lose the alert.**
Rows are written to `notify_sent` only *after* a send succeeds. A route that is
down writes nothing, so the alert stays unacknowledged and unsent and goes next
time. The worker exits 0 whatever happens, so a broken route can never fail a
timer or block anything else, and every attempt lands in `notify_log` with the
route's **name and kind and never its address or its token**. That log is safe
to paste into a bug report.

## Setting one up

On the dashboard: **Notifications**. Or from the shell:

```
genkan-notify add ntfy dad-phone
  Target URL (an ntfy topic URL, or a webhook URL): ‹typed, not echoed›
genkan-notify test dad-phone
```

Leave `--target` off and you are prompted, which keeps the URL out of your shell
history and out of `ps`. **For an ntfy route the topic name is the password**:
anyone who knows it can read your notifications and post to them. Make it long
and random (`openssl rand -hex 16`), and better still run your own ntfy server so
the messages never touch anybody else's.

Then prove it. A notification setup nobody has tested is a notification setup
that does not work, which is why both the CLI and the page push you at the test
button the moment a route is added.

```
genkan-notify list                  the routes, their state, their last result
genkan-notify pending               what would go next, without sending it
genkan-notify set dad-phone --quiet 21:30-07:00
genkan-notify set dad-phone --severity urgent
genkan-notify log 20                the last attempts, good and bad
```

Everything is in `docs/CLI.md`.

### Where the secrets live

A target URL and a token are secrets, and they live in **one place: the
database**, in `notify_routes`. Never in a tracked file, never in `config.env`,
never in a log line, and never on a command line where `ps` can read them. The
worker hands them to its sender in environment variables, and the sender scrubs
them out of any error message before it comes back, because urllib is happy to
put a whole URL in an exception and that exception ends up in the journal.

The dashboard shows only a route's **host** (`https://ntfy.sh`), which is enough
to tell two routes apart and gives away nothing.
Until 2026-10-21 it did not quite: the host was cut out of the address with a
pattern that kept a webhook's `user:password@` in front of it, and ran on
through `?topic=...` or `#...` when no path followed the host, so those were
printed on the Notifications page. It now comes from the URL parser, whose host
never holds the credentials, and an address that will not parse is not shown
at all. `test/notify-api-test.sh` checks the page for every part of every
route's address beyond the host, and for every token.

## Which alerts exist today

Be honest about this, because the notifier can only send what something raises.
Today the `alerts` table is written by these:

| category | raised by | severity |
|---|---|---|
| `self-harm`, `tor`, `darknet`, `drugs`, `proxy-vpn`, … | `bin/genkan-alerts`, from flagged DNS lookups | from `flag_domains` |
| `iot-policy` | `bin/genkan-iot-policy` when the household policy does not apply cleanly | `warn` / `urgent` |
| `gateway` | `gateway/entrypoint.sh`, mostly the segment guard | `urgent` |
| `motion` | the dashboard (dashboard/cameras.mjs): a camera with motion alerts on saw what the parent chose (movement, a person, a pet, a vehicle), from the camera's own detection. Then quiet for the camera's gap (10 minutes) | `warn`, or `urgent` if set |
| `bark` | `genkan-barkwatch` (docs/CAMERAS.md): a camera with bark alerts on has heard a dog barking for the camera's number of minutes in a row (2 by default), then a reminder every 10 minutes while it carries on | `warn`, or `urgent` if set |
| `alarm` | `genkan-barkwatch`: a camera with alarm alerts on has heard an alarm or a siren (a house alarm, a car alarm, a smoke alarm) on 10 of the last 20 seconds, then a reminder every 10 minutes while it sounds | `urgent` by default, so it comes through quiet hours |
| `dog-cry` | `genkan-barkwatch`: a camera with crying alerts on has heard a dog crying or yelping, not barking, on 6 of the last 15 seconds | `urgent` by default |
| `camera` | `gateway/entrypoint.sh`, the camera watch: something other than the camera hub reached for a camera a parent named for it, or that camera tried to start a conversation with the host, the house network or the tailnet. Once per source, camera and port a day | `urgent` (the hub's own address on a port it may not use: `warn`) |
| `dns-ingest` | `bin/genkan-dnslog` when it cannot read AdGuard's query log | `urgent` |
| `house-lan` | `bin/genkan-segwatch`, a child's device seen on the house network (at most once per device every six hours) | `warn` |
| `segment` | `bin/genkan-segwatch`, every ten minutes, when a second DHCP or DNS server is heard on the running island (at most one an hour) | `urgent` |
| `watch` | `bin/genkan-watch`: something on the box has been broken for ten minutes (the firewall, the kids' card, a job failing every run, a route that cannot deliver). One per problem, then at most daily | `urgent` |
| `watch-digest` | `bin/genkan-watch digest`, 07:30: what has been less than right for half an hour or more, in one message | `warn` |
| `watch-clear` | `bin/genkan-watch`: a problem it alerted on has cleared | `warn` |
| `weekly-digest` | `genkan-notify digest`, Monday 08:00 once a parent enables `kids-weekly-digest.timer`: last week's digest is ready. One per week | `warn` |

Wording is seeded and ready for `devices` (a device nobody has claimed), `time`
(a child out of time) and `earn` (a job waiting for approval), **but nothing
raises those rows on a real box yet.** They appear in the public demo, because
`demo/seed.sql` writes them by hand. So a route set to "everything" today will
be quieter than the wording table suggests, and that is a gap in the alert
producers, not in this layer. Two more are listed in `docs/tor-and-safety.md`
and `RECOMMENDATIONS.md` as still-missing tripwires.

## Sending the digest itself: a private route (PROPOSED, not built)

Everything above is about messages a lock screen may show. The weekly digest
is the other kind of thing: `genkan-report all last` names each child, lists
their ten most looked-up sites, and under "Worth a chat" lists their alerts and
every watch-list match by domain and time, self-harm included. Today the
Monday message only says it is ready, because no route kind may carry that.
This section is the design for one that may. It is proposed, not built, and it
needs a change to PRIVACY-CHARTER.md before it can be (DECISIONS.md, "Where the
digest itself may go"). Nothing below sends anything yet.

**A private route is a class of kind, not a new sender.** It goes in
`genkan-notify` beside `ntfy` and `webhook`, in the same `PY_SEND`, run by the
same `run`, under the same never-twice, quiet hours, rate limits and log.
Three candidate kinds, compared in DECISIONS.md: `email` (the household's own
SMTP server), `matrix` (a room on a homeserver) and `signal` (through a
signal-cli service the household runs). The proposal is `email` first and
`matrix` second; `signal` is not proposed.

**What a private route still sends as an ordinary route.** Every alert, with
the same wording and the same two gates as ntfy: `name_ok` and `detail_ok`
on the wording row, `include_detail` on the route, and the route can only
widen as far as the row allows. A private route is still read on a phone, and
its preview still lands on a lock screen. Being private changes nothing for
any alert.

**What only a private route may add: the digest.** One new switch on the
route, `include_digest`, default off, which the schema allows only on a
private kind. When it is on, the `weekly-digest` alert carries the digest
itself, built at send time by the same code as `genkan-report`, under the
ready message:

- **The opening is the safe wording.** The email's subject and first lines,
  or the Matrix message's first line, are the `weekly-digest` row's title and
  body, which name nobody. That is the part a lock screen preview shows. The
  digest follows below a rule (email) or as an attached text file (Matrix),
  where no preview reaches.
- **The digest leaves out what a lock screen may never carry, even here.** For
  every category whose wording row has `detail_ok` false (`self-harm`, `tor`,
  `darknet`, `drugs`, `extreme`, `proxy-vpn`), "Worth a chat" gives the
  category and a count, never a domain or a time: "One care thing this week.
  It is on the dashboard at home; read it somewhere private." The same column
  that keeps those categories off a lock screen keeps them out of a mailbox.
  A household that wants them sent is choosing that for itself by changing
  the row, in its own database, and nothing in Genkan does it for them.
- **Names and sites are in it.** That is the point of the route, and why it is
  a private kind only, off by default, and switched on per route by a parent
  who has been told what leaves.

**Failure.** As every route: `notify_sent` is written only after the send
succeeds, a failed route waits `retry_after_fail_sec` and tries again, and the
alert is never lost. Two differences:

- The 12 hour horizon would retire a week's digest after half a day of a
  mail server being down. The `weekly-digest` alert gets its own horizon on a
  route with `include_digest` (three days), so a Monday outage is a Tuesday
  digest, not none.
- "Sent" means the household's server accepted it. A mail server can still
  bounce it later, and Genkan has no inbox to hear that. The route's
  `last_ok_at` says when a server last took a message, and that is all it can
  honestly say.

**Not a recipient list.** The address is typed by a parent for a route, as
an ntfy topic is now. There is no default address, no "send to the other
parent" field and no import. Each route is one destination, the household's
own (charter P6).

**What a household supplies.** Names only; values live in the gitignored
`secrets.env` and `config.env`, or on the route, never in a tracked file:

| kind | on the route | in secrets.env / config.env |
|---|---|---|
| `email` | `target`: the parent's address | `GENKAN_SMTP_HOST`, `GENKAN_SMTP_PORT`, `GENKAN_SMTP_USER`, `GENKAN_SMTP_PASSWORD`, `GENKAN_SMTP_FROM`, `GENKAN_SMTP_TLS` (`starttls` or `tls`) |
| `matrix` | `target`: the room id; `token`: the access token | `GENKAN_MATRIX_HOMESERVER` |
| `signal` (not proposed) | `target`: the parent's number | `GENKAN_SIGNAL_API`, `GENKAN_SIGNAL_NUMBER` |

## On the phone itself: the dashboard as an app, with push

Built 2026-11-17 (not yet deployed when written). Add the dashboard to a
phone's home screen and it opens as an app, with Genkan's icon and no browser
bar around it. On the Notifications page, "Send Genkan alerts to this phone"
signs that phone up: its alerts then arrive as the phone's own notifications,
like any app's.

Once per box, before the first phone:

    node dashboard/webpush.mjs keys      # prints three lines
    # add them to secrets.env, then restart the dashboard (and deploy, which
    # installs the sender genkan-notify runs)

Then on the phone: open the dashboard at its https address (a browser offers
notifications only to a secure page), add it to the home screen ("Install app"
or "Add to home screen"), open it from there, and tap the button. Each phone
becomes a route of its own, kind `webpush`, named `phone-<n>`: warnings and
up, quiet 22:00 to 07:00 with urgent let through, and every other rule a route
has. Change any of it in the route list like any route; send it a test there.

What leaves the house: the message, encrypted for that one phone (RFC 8291),
to the push service its browser chose (Google's for Chrome on Android,
Apple's on an iPhone). The push service carries it and cannot read it; it does
learn that this box sent that phone something, and when. The subscription's
address is as good as a password for that phone's notifications: it is kept
in `push_subscriptions`, checked to be a real push service before anything is
sent to it (otherwise a subscription could make this box POST anywhere it can
reach), and never shown on a page or in a log. A phone that unsubscribes is
removed the first time its push service says so.

Removing a phone's route signs that phone off too, and a phone's route has no
address to edit. If the box's keys are ever made again, every phone must sign
up again; tapping the button does that, dropping the sign-up made with the old
key.

**Who can sign a phone up.** Anyone who can open the dashboard: the tailnet is
its boundary for reading, and every page hands its visitor the control token
(the token stops another web site, not another device on the tailnet). So a
device you let onto the tailnet, or share the box with, can sign itself up for
alerts about the children, with the lock-screen wording (detail is off on a
new phone route). Keep the tailnet to the parents' own devices, or settle who
may do what before sharing the dashboard with anyone (ROADMAP, sharing).

## A command route: a text, a chat message, anything a program can send

Built 2026-11-17, for a household that already has its own way to send a text
or a WhatsApp message (an SMS gateway on the same box, say). A `command` route
runs a program you put in `/etc/genkan/notify.d`, and that program sends the
message however it likes:

    sudo install -d -o root -g root -m 755 /etc/genkan/notify.d
    install -m 700 my-texter /etc/genkan/notify.d/   # owned by you, not root
    genkan-notify add command phone --target /etc/genkan/notify.d/my-texter --severity warn
    genkan-notify test phone

The program gets the message in its environment (`N_TITLE`, `N_BODY`,
`N_SEVERITY`, `N_CATEGORY`, `N_COUNT`, `N_PRIORITY`), nothing on its command
line, nothing on stdin, and a clean PATH. It should exit 0 when it sent. Every
rule on a route still applies: severity, categories, quiet hours, never twice,
the rate limits.

Why it is fussy. `genkan-notify` runs as root, so a route that ran any program
would be a way to run code as root. So the program must be in that one folder
(which only root can add to), must be a real file and not a link, and neither
it nor the folder may be writable by anyone but its owner. It runs as the user
who owns it, not as root unless root owns it. All of that is checked again at
every send, not only when the route is added. Command routes are added from the
command line only; the Notifications page cannot make one.

The sender's own login (an API key, the phone number) stays in the program's
own config, never in Genkan's database or in a message.

## Extension points

Two routes are declared in the schema and refused by the worker, on purpose: a
half-built route that accepts a configuration and then never sends anything is
worse than no route, because a parent believes they are covered.

**Email**, via a household's own SMTP server. The place for it is the sender in
`bin/genkan-notify` (`PY_SEND`), which already receives the title, the body, the
priority and the target in its environment. The design, including the server
settings and what it may carry beyond the safe wording, is the private route
section above. An email is only slightly more private than a lock screen; it
is read on the same phone.

**Home Assistant, directly.** It works today behind a webhook: point a route at
an HA webhook trigger and the JSON body arrives as `trigger.json`. A first-class
route would post to `/api/services/notify/notify` with a long-lived token, which
is one more `elif` in the same sender. Worth doing, because HA is the thing many
self-hosters already run, and it puts the household back in charge of which
phones ring.

Both should arrive with tests in `test/notify-test.sh` and a row in the table at
the top of this file that stops saying "not built".

## Tests

```
test/notify-test.sh        41 checks, no sudo, its own throwaway database and
                           its own local listener. It never touches the
                           household database and never sends anything to a
                           real address.
test/schema-test.sh        proves a fresh install has no routes, and that the
                           sensitive wording rows may name nobody and quote
                           nothing.
```

The assertion to keep if you keep only one: a self-harm alert, on a route that
has asked for every detail it is allowed to have, still reaches the phone with
no child's name, no site, and no word that says what it is about.
