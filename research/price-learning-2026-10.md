# Paying for learning rather than recall, 2026-10-20

The open question in LEARN-TO-EARN.md, "what a minute should cost", worked
through for the four unbuilt rules: the first pass of a bank worth more than
the tenth, a round worth more after reading the bank, a premium for a question
once missed, and pricing the difficulty ramp. For each: the signal it uses, how
a clever child would game it, the cap that stops that, and the schema it needs.
Docs only; nothing here is built. The proposal is in DECISIONS.md, "Paying for
learning, not just recall".

## What a round pays today

From `gradeRound` in dashboard/portal.mjs and `earn_settings_effective`:

- A pass pays the bank's minutes (`quizMinutes`: the child's per-bank rate,
  else the bank's `minutes_per_pass`, else the household default of 10).
- A perfect round adds the mastery bonus (5 by default).
- Each bank pays once every six hours (`quiz_cooldown_min`), counted from the
  last **pass**.
- Quizzes pay at most 30 minutes a day (`quiz_daily_cap_min`), the bonus
  included.
- A fail pays nothing, starts no cooldown and is logged.

Nothing else moves the price. A round of warm-ups pays the same as a round of
stretch questions, the twentieth pass of times tables the same as the first
pass of chemistry.

## The owner's position, and what it means in numbers

> "In order to earn 15 minutes of gaming, you should be learning and applying
> your learnings for at least that long. If they spend an hour looking at
> Wikipedia, doing some research and then answering questions, they should
> [earn] at least 50% of that time in game, which makes it half an hour. They
> can also just answer questions they might be good at already and get 15
> minutes."

Two rates for two things, and both have a number:

- **Recall** (answering what you already know): about **15 minutes a day**.
  Worth something, not much.
- **Learning** (finding out, then applying it): **about half the time
  spent**, so an hour's real work is about half an hour, which is today's
  daily cap.

Today the two are indistinguishable, so recall alone can reach the full 30:
three banks a child already knows, ten minutes each.

**What Genkan can and cannot see.** It cannot measure time spent learning. It
sees domains, not pages (PRIVACY-CHARTER.md P3), lookups, not reading time, and
devices, not children. What it can see are four things that go with learning
and do not go with recall: a bank the child has not mastered yet, the study
page opened some time before, a question they used to get wrong now got
right, and how hard the questions they got right were. None of them is
learning; each is evidence of it. The design pays for evidence, and says so
to the child.

## The recall ceiling: how the position becomes a rule

Every rule below adds minutes to a round that shows a learning signal. On their
own they would make a learning child richer without making a recall-only child
any poorer, and the owner's position is about both. So the proposal starts with
one rule that is not a premium:

**Two daily ceilings.** A round that shows any learning signal (a first pass,
reading first, a missed question fixed) counts towards the full daily cap, 30
as now. A round that shows none counts towards a lower **recall cap**, 15 by
the owner's number. A child who only answers what they know stops at 15; a
child who learns can reach 30. The cooldown and the full cap stay as they are.

- Signal: the round's own pay breakdown (below).
- Gaming: dress a recall round as a learning round. That is what the caps on
  each rule below are for; the recall ceiling is only as good as they are.
- Schema: `earn_settings.recall_daily_cap_min int` (NULL = no separate
  ceiling, today's behaviour), and the per-round breakdown below so the portal
  can add up today's recall minutes.

## Rule 1. The first pass of a bank is worth more than the tenth

**What it pays.** A bonus on the first pass of a bank (+5 by default), and the
base price stepping down for a bank passed many times: full price for passes 1
to 9, half from the tenth (never below the recall floor of half). Learning
something new is worth more than proving it again.

**Signal.** `quiz_rounds` (child, bank, `passed`, `ts`): the count of earlier
passed rounds in this bank. Kept 730 days (`retention`), so "first" means
first in two years, which is honest enough.

**How a clever child games it.**

- *Bank hopping down the years.* A Year 8 child takes the Years 1 to 3 banks
  for the first-pass bonus: forty first passes of things they already know.
- *Fail first, pass later.* No effect: only passes count, and a fail costs
  nothing either way.
- *A parent writing a new bank by request* ("make me another one"). Not
  gaming, and fine.

**The cap.** The first-pass bonus is paid only for a bank whose year band
reaches the child's year (`year_to` at or above `kidYear()`; a bank with no
band counts, since general-interest banks have none). A bank below their year
still pays its base price, so nothing is lost by doing it, only the bonus. And
like every bonus it sits inside the daily cap.

**Schema.** `earn_settings.first_pass_bonus_min int` (NULL or 0 = off) and
`earn_settings.repeat_after_passes int` (the pass from which the price
halves; NULL = never). The count needs no new table.

## Rule 2. A round is worth more after reading the bank

**What it pays.** A bonus (+5 by default) when the child opened the bank's
study page ("Read up") **at least two hours and at most three days before**
the round.

**Signal.** `quiz_study_visits` (child, bank, `ts`), which the study page
already writes. It is specific to one bank and one child, recorded in the
house, and already counted in the open: the house board's "Keenest reader"
spotlight is built from it (badges.mjs; the board itself is off by default).

**Why not `dns_log`.** The owner's example is an hour on Wikipedia, and the
gateway does see that lookup. It cannot be priced:

- Genkan sees the domain, never the page (P3), so `en.wikipedia.org` says
  nothing about astronomy rather than anything else.
- A lookup is not time. One lookup can be an hour's reading or a two-second
  click; a cached name is not looked up again at all.
- It is per device, not per child, and a shared tablet is shared.
- It is kept 30 days and is the most sensitive table in the house; paying from
  it would make "how much did you browse" a number a child is rewarded for
  inflating, which turns the reading list into something to farm.

It stays what it is now: something a parent can read on the child's page. If
a future study note or tutor lives on the box (docs/LEARNING.md), its own
visits are a better signal than any lookup.

**How a clever child games it.**

- *Open Read up, then quiz straight away.* The study page shows every
  question with its answer. Reading it and passing a minute later is copying
  out the answer key, not learning.
- *Open every study page once, then quiz across the week.* One tap per bank
  buys a bonus on all of them.
- *Leave the page open.* Only a problem for a rule that measured time on the
  page, which this one deliberately does not.

**The cap.** The window does the work: a visit counts only from two hours to
three days before the round. Reading the answers and quizzing at once earns no
bonus; reading yesterday and passing today is remembering, which is the thing
worth paying for, and the round's questions are freshly sampled from the whole
bank. One visit pays one bonus: a visit is spent by the round it paid for. And
the bonus is inside the daily cap.

**Schema.** `earn_settings.read_first_bonus_min int` (NULL or 0 = off).
`quiz_study_visits` gains `spent_round_id bigint REFERENCES quiz_rounds(id)
ON DELETE SET NULL`, so a visit pays once. `quiz_study_visits` is also missing
from `retention` today; it should be added (730 days, as `quiz_rounds`) in the
same change, because the table becomes something money depends on.

## Rule 3. A premium for a question once missed, now got right

**What it pays.** +1 minute for each question in the round that the child got
wrong in an earlier round and gets right now, at most +3 a round. Optionally
the ramp prefers the child's own misses when it builds a round, so the chance
comes up (that is a change to which questions are served, not to pay).

**Signal.** `quiz_answers` (`question_id`, `correct`) joined to `quiz_rounds`
for the child, the bank and the time. The join matters: question ids are
unique within a bank, not across banks (40 ids are shared between the shipped
banks), so a miss is (bank, question), never the question id alone.

**How a clever child games it.**

- *Plant misses for free.* A failed round costs nothing, so a child can fail
  a round on purpose, getting everything wrong, and bank ten "misses" to cash
  in later. This is the obvious one, and it would work today if the rule were
  built naively.
- *Miss the same question every other time* to be paid for fixing it again
  and again.
- *Read the answer on the result page, then answer it right in the next
  round.* The result page explains every miss, which is the point of it.

**The cap.** A miss counts only if it was in a **passed** round, where getting
a question wrong on purpose costs the perfect-round bonus and risks the pass.
A question pays its premium **once, ever**, for that child. The right answer
must come **a day or more** after the miss, so seeing the explanation and
answering at once pays nothing; remembering it tomorrow does. Practice rounds,
which re-serve missed questions and pay nothing, stay paying nothing. +3 a
round at most, inside the daily cap.

**Schema.** A new table, `quiz_question_premiums (child_id, bank_id,
question_id, round_id, ts, PRIMARY KEY (child_id, bank_id, question_id))`, so
"once ever" is a key, not a query. Kept as long as `quiz_rounds` (a
`retention` row). No change to `quiz_answers`.

## Rule 4. Pricing the difficulty ramp

**What it pays.** The base price scaled by how hard the questions the child
got right were: the mean difficulty of the correct answers, 1 to 5, mapped to
a multiplier from 0.8 (all warm-ups) to 1.25 (mostly stretch), 1.0 at 3. A
round of warm-ups pays a little less than today, a round of stretch questions
a little more.

**Signal.** `quiz_answers.difficulty` and `correct`, which the ramp already
writes for every question it served (`logRound`). Unlabelled banks have no
difficulty and keep the multiplier at 1.0.

**A gap this closes that exists today.** The ramp builds the next round from
recent form, and if the child's most recent round in **any** bank was a
fail, the next round is "building": the easiest mix. A fail costs nothing,
so a child can fail one round on purpose (submit it blank) and get an easy
round in the bank they want, paying exactly what a hard one pays. Pricing
difficulty makes that sandbagging cost something: the easy round pays 0.8.

**How a clever child games it.**

- *Sandbag* (above): now self-defeating.
- *Answer only the hard ones right.* The multiplier is from the correct
  answers, so skipping warm-ups would raise it, but the pass mark still has
  to be met, and the ramp's passability guard puts most of the round at or
  below the child's comfort level, so a pass is mostly warm-ups anyway.
- *Inflated labels.* A bank whose author marked everything 5 pays 1.25 for
  everything. Shipped banks are reviewed; a parent's own bank is the
  parent's; an imported community package is a stranger's. The validator can
  refuse a bank where most questions sit at one level (the ramp already
  treats a mostly unlabelled bank as unlabelled).

**The cap.** The multiplier is bounded (0.8 to 1.25), so the most a round of
stretch questions adds to a ten-minute pass is two or three minutes, and it
sits inside the daily cap. A bank needs a spread of difficulties to be priced
at all.

**Schema.** `earn_settings.difficulty_pricing boolean` (NULL or false = off).
No new signal.

## The round's breakdown, which every rule needs

Every rule changes what a round pays, so every round should say how its pay
was made, for three readers: the child (the result page's "what you earned and
why" line already exists and would list each part in a sentence), the parent
(the bank and child pages), and the next round (the recall cap needs today's
recall minutes).

**Schema.** `quiz_rounds` gains `pay jsonb` (NULL for rounds before the
change), for example `{"base": 10, "difficulty": 1.1, "first_pass": 5,
"read_first": 5, "fixed": 2, "perfect": 0, "learning": true, "capped": 3}`.
One column, read by the portal and the dashboard, never by anything that
decides access.

## Worked example, with the owner's numbers

Settings: recall cap 15, full cap 30, first pass +5, read first +5, fixed
question +1 (3 a round), difficulty pricing on, base 10.

| | Child A, recall only | Child B, learning |
|---|---|---|
| Round 1 | times tables, passed many times before, warm-ups: 10 x 0.8 = 8 | astronomy, opened Read up yesterday, first pass, mean difficulty 3.4: 10 x 1.1 = 11, +5 first pass, +5 read first = 21 |
| Round 2 | world capitals, known well: 10, of which 7 fit under the recall cap of 15 | chemistry, two questions missed last week now right: 10 + 2 = 12, of which 9 fit under the cap of 30 |
| Round 3 | flags: 10, of which nothing fits: the recall cap is reached | (capped for the day) |
| Day's total | **15** | **30** |

Child A gets the owner's fifteen; child B, who read yesterday and moved on to
new material, gets the full half hour. A child who does a bit of both lands in
between.

## What a child is told

The risk section of LEARN-TO-EARN.md says a rule a child understands and would
not resent beats a rule that is hard to game. Each rule above is one sentence
on the result page:

- "+5 because it is your first pass of this bank."
- "+5 because you read up on it yesterday." (and, inside the two hours: "Read
  up counts from two hours before a round, so it is a bonus tomorrow.")
- "+2 for two questions you used to miss."
- "Harder questions this time, so 11 instead of 10."
- "That is 15 minutes from questions you already knew today, which is the
  most. A new bank, or one you have read up on, still pays."

Nothing is hidden from the child (P7): the rules are on the page, as the
cooldown and the cap already are.

## What this paper does not settle

- **The numbers.** The ones above are the owner's position turned into
  defaults, not tested on a child. The first fortnight of `quiz_rounds.pay`
  is what to look at.
- **Whether to ship any of it on by default.** Every setting is NULL, which is
  today's behaviour, until a household sets it. The recall ceiling in
  particular cuts what a recall-only child earns, which is a parent's call to
  make and to explain, like the social limit.
- **Time spent learning.** Not measured and not proposed. A dwell timer on the
  study page is beaten by leaving the tab open; the spacing windows are the
  substitute.
