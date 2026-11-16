#!/usr/bin/env python3
"""The main flows, in a real browser. Run by test/e2e-test.sh, never by hand
against a household: it presses the parent's buttons.

The wrapper starts a throwaway dashboard and portal and passes:
  E2E_DASH, E2E_PORTAL   the two base URLs
  E2E_CALLS              the file the stand-in genkan writes each call to
  E2E_PG, E2E_DB         the postgres container and the throwaway database
  E2E_QUIZ_DIR           portal/quizzes, to know the right answers
  E2E_SHOTS              optional: a directory for a screenshot per step
  E2E_HEADED=1           optional: show the browser

Every check prints PASS or FAIL; the exit code is 1 if any failed. Each page
visit also fails on an uncaught script error, a console error or a 5xx, which
is the class of bug the curl suites cannot see.
"""
import html, json, os, re, subprocess, sys, time
from playwright.sync_api import sync_playwright

E = os.environ
DASH, PORTAL, CALLS = E["E2E_DASH"], E["E2E_PORTAL"], E["E2E_CALLS"]
SHOTS = E.get("E2E_SHOTS") or ""
KID = "Rangi"            # the browser is Rangi's tablet (127.0.0.1)
BANK = "times-tables"
passed = failed = 0


def ok(name):
    global passed
    passed += 1
    print(f"  \033[32mPASS\033[0m  {name}", flush=True)


def bad(name):
    global failed
    failed += 1
    print(f"  \033[31mFAIL\033[0m  {name}", flush=True)


def check(cond, name, why=""):
    ok(name) if cond else bad(f"{name}{': ' + why if why else ''}")
    return cond


def sql(q):
    r = subprocess.run(["docker", "exec", "-i", E["E2E_PG"], "psql", "-U", "postgres", "-d", E["E2E_DB"], "-tAc", q],
                       stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=30)
    return r.stdout.strip()


def calls():
    try:
        with open(CALLS) as f:
            return f.read().splitlines()
    except OSError:
        return []


def wait_call(prefix, before, secs=6):
    """The stand-in CLI call that starts with prefix, made after `before` calls."""
    end = time.time() + secs
    while time.time() < end:
        new = calls()[before:]
        hit = [c for c in new if c.startswith(prefix)]
        if hit:
            return hit[0]
        time.sleep(0.1)
    return None


class Watch:
    """Collects what went wrong on a page while it was open."""
    def __init__(self, page):
        self.errors = []
        page.on("pageerror", lambda e: self.errors.append(f"script error: {e}"))
        page.on("console", lambda m: m.type == "error" and self.errors.append(f"console: {m.text[:160]}"))
        page.on("response", lambda r: r.status >= 500 and self.errors.append(f"HTTP {r.status} {r.url}"))

    def take(self):
        e, self.errors = self.errors, []
        return e


def shot(page, name):
    if SHOTS:
        os.makedirs(SHOTS, exist_ok=True)
        # "dashboard /kid/rangi at 390" is a step name, not a path.
        safe = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
        page.screenshot(path=os.path.join(SHOTS, f"{safe}.png"), full_page=True)


def visit(page, watch, url, name):
    watch.take()
    r = page.goto(url, wait_until="networkidle", timeout=30000)
    shot(page, name)
    errs = watch.take()
    check(r is not None and r.status == 200 and not errs, f"{name} opens cleanly",
          f"HTTP {r.status if r else '?'}; " + "; ".join(errs[:3]))
    return r


def answer_quiz(page, bank, wrong=0):
    """Click an answer for every question: the right one, except the first `wrong`."""
    with open(os.path.join(E["E2E_QUIZ_DIR"], f"{bank}.json")) as f:
        by_prompt = {q["prompt"].strip(): q for q in json.load(f)["questions"]}
    prompts = page.locator("[id^=qp]")
    n = prompts.count()
    unknown = 0
    for i in range(n):
        pid = prompts.nth(i).get_attribute("id")
        text = re.sub(r"^\d+\.\s*", "", prompts.nth(i).inner_text().strip())
        q = by_prompt.get(text)
        group = page.locator(f'[role=radiogroup][aria-labelledby="{pid}"]')
        labels = group.locator("label")
        right = q["choices"][q["answer_index"]].strip() if q else None
        if q is None:
            unknown += 1
        pick = None
        for j in range(labels.count()):
            is_right = labels.nth(j).inner_text().strip() == right
            if (i < wrong) != is_right:
                pick = labels.nth(j)
                break
        (pick or labels.first).click()
    return n, unknown


# Anything that sticks out past the right edge of its card, ignoring what sits
# inside a box that scrolls on purpose. The page-wide sideways check misses
# this: on 2026-10-20 the first quiz row's Read up hung 20 px past the card on
# a phone, still inside the screen.
POKES_OUT = """() => {
  const out = [];
  for (const card of document.querySelectorAll('.card')) {
    const edge = card.getBoundingClientRect().right;
    for (const e of card.querySelectorAll('*')) {
      const r = e.getBoundingClientRect();
      if (!r.width || r.right <= edge + 1) continue;
      let p = e.parentElement, scrolls = false;
      while (p && p !== card) { if (getComputedStyle(p).overflowX !== 'visible') { scrolls = true; break; } p = p.parentElement; }
      if (!scrolls) out.push((e.className || e.tagName).toString().slice(0, 30) + ' +' + Math.round(r.right - edge) + 'px');
    }
  }
  return out;
}"""


def bank_link(page, sel):
    """A bank's link on the portal's front page. The banks furthest from the
    child's year sit folded in "more subjects", so open that first if need be."""
    link = page.locator(sel)
    if link.count() and not link.first.is_visible():
        page.locator("details.more-q > summary").click()
    return link.first


def kid_flows(browser):
    print("== the child, on a phone-sized screen ==")
    ctx = browser.new_context(viewport={"width": 390, "height": 844}, device_scale_factor=2)
    page = ctx.new_page()
    w = Watch(page)
    rid = sql(f"SELECT id FROM children WHERE name='{KID}'")
    earned0 = int(sql(f"SELECT count(*) FROM time_events WHERE child_id={rid} AND kind='earn'") or 0)

    visit(page, w, PORTAL + "/", "portal home")
    page.locator("details.more-q > summary").click()
    poke = page.evaluate(POKES_OUT)
    check(not poke, "nothing on the portal's front page sticks out of its card at 390 px", ", ".join(poke[:4]))
    page.goto(PORTAL + "/", wait_until="networkidle")
    check(KID in page.content(), f"the portal knows this device is {KID}'s, with no PIN and no ?kid=")
    before_h1 = page.locator("h1").first.inner_text()
    check("up" in before_h1.lower(), f"{KID} starts out of time", before_h1)

    # The Learning home, and its year picker (an onchange submit).
    page.locator('a[href="/learn"]').first.click()
    page.wait_for_load_state("networkidle")
    check(page.url.endswith("/learn") and "Learning" in page.locator("h1").first.inner_text(),
          "the Learning link opens the Learning home", page.url)
    opts = page.locator("#year option")
    if opts.count() > 1:
        val = opts.nth(opts.count() - 1).get_attribute("value")
        page.select_option("#year", val)
        # The change submits the form; wait for that page, not the one already loaded.
        try:
            page.wait_for_url(f"**/learn?year={val}", timeout=8000)
        except Exception:
            pass
        page.wait_for_load_state("networkidle")
        check(f"year={val}" in page.url, "picking a school year reloads the shelf for that year", page.url)
    errs = w.take()
    check(not errs, "the Learning home runs without script errors", "; ".join(errs[:3]))

    # Read up first: the study page shows answers and why.
    page.goto(PORTAL + "/", wait_until="networkidle")
    bank_link(page, f'a.study-link[href="/study/{BANK}"]').click()
    page.wait_for_load_state("networkidle")
    shot(page, "portal study")
    check(page.locator(".s-a").count() > 0, "Read up opens the bank's answers, with no quiz to pass")

    # A quiz, failed on purpose: the result explains, the practice round pays nothing.
    page.goto(PORTAL + "/", wait_until="networkidle")
    bank_link(page, f'a.qcard[href="/quiz/{BANK}"]').click()
    page.wait_for_load_state("networkidle")
    n, unknown = answer_quiz(page, BANK, wrong=5)
    check(n > 0 and unknown == 0, f"the quiz page shows {n} questions, each one from the bank", f"{unknown} not found")
    page.locator("form[action='/quiz/submit'] button").last.click()
    page.wait_for_load_state("networkidle")
    shot(page, "portal quiz failed")
    body = page.inner_text("body")
    check("No minutes this time" in body and "You said" in body,
          "a failed round pays nothing and explains every missed question", body[:160])
    earned1 = int(sql(f"SELECT count(*) FROM time_events WHERE child_id={rid} AND kind='earn'") or 0)
    check(earned1 == earned0, "and nothing is written to the ledger for it", f"{earned0} -> {earned1}")
    practice = page.locator("text=practice, no minutes")
    if check(practice.count() > 0, "the result offers a practice round of the missed questions"):
        practice.first.click()
        page.wait_for_load_state("networkidle")
        n2, _ = answer_quiz(page, BANK)
        page.locator("form button").last.click()
        page.wait_for_load_state("networkidle")
        shot(page, "portal practice")
        earned2 = int(sql(f"SELECT count(*) FROM time_events WHERE child_id={rid} AND kind='earn'") or 0)
        check(earned2 == earned0, f"a practice round of {n2} pays nothing, even all right", f"{earned0} -> {earned2}")

    # A quiz passed: the minutes land, and the front page says so.
    def quiz_minutes():
        page.goto(PORTAL + "/me", wait_until="networkidle")
        m = re.search(r"earned (\d+) minutes from quizzes", page.inner_text("body"))
        return int(m.group(1)) if m else None
    me0 = quiz_minutes()
    page.goto(PORTAL + f"/quiz/{BANK}", wait_until="networkidle")
    answer_quiz(page, BANK)
    page.locator("form[action='/quiz/submit'] button").last.click()
    page.wait_for_load_state("networkidle")
    shot(page, "portal quiz passed")
    body = page.inner_text("body")
    earned3 = int(sql(f"SELECT count(*) FROM time_events WHERE child_id={rid} AND kind='earn'") or 0)
    check(earned3 == earned0 + 1, "a passed round is paid once, in the ledger", f"{earned0} -> {earned3}; {body[:160]}")
    page.goto(PORTAL + "/", wait_until="networkidle")
    after_h1 = page.locator("h1").first.inner_text()
    check(after_h1 != before_h1, f"{KID}'s front page no longer says time is up", after_h1)
    me1 = quiz_minutes()
    check(me0 is not None and me1 is not None and me1 > me0, "My time counts the round in what was earned from quizzes",
          f"{me0} -> {me1}")

    # A job: offered by the child, waiting for a parent. Only a job that needs
    # approval waits; a trusted one (needs_approval false) pays at once.
    page.goto(PORTAL + "/", wait_until="networkidle")
    pend0 = int(sql(f"SELECT count(*) FROM earn_claims WHERE child_id={rid} AND status='pending'") or 0)
    tid = sql(f"""SELECT t.id FROM task_offer_effective o JOIN tasks t ON t.id=o.task_id
                   WHERE o.child_id={rid} AND t.needs_approval AND t.active
                     AND NOT EXISTS (SELECT 1 FROM earn_claims e WHERE e.child_id={rid} AND e.task_id=t.id
                                       AND e.ts::date=CURRENT_DATE)
                   ORDER BY t.id LIMIT 1""")
    page.locator(f"form:has(input[name=task][value='{tid}']) button.claimbtn").click()
    page.wait_for_load_state("networkidle")
    shot(page, "portal job offered")
    pend1 = int(sql(f"SELECT count(*) FROM earn_claims WHERE child_id={rid} AND status='pending'") or 0)
    check(pend1 == pend0 + 1, "I did this offers the job to a parent and pays nothing yet", f"{pend0} -> {pend1}")

    for path, name in (("/badges", "portal badges"), ("/me", "portal my time"), ("/hub", "portal hub"),
                       ("/learn", "portal learning"), (f"/study/{BANK}", "portal study page")):
        visit(page, w, PORTAL + path, name)
        poke = page.evaluate(POKES_OUT)
        check(not poke, f"nothing on {path} sticks out of its card at 390 px", ", ".join(poke[:4]))
    ctx.close()


DASH_PAGES = ["/", "/live", "/week", "/trends", "/analytics", "/earn", "/devices", "/family",
              "/settings", "/notify", "/system", f"/kid/{KID.lower()}"]


def parent_tour(browser):
    print("== the parent: every page, laptop and phone ==")
    for width in (1280, 390):
        ctx = browser.new_context(viewport={"width": width, "height": 900})
        page = ctx.new_page()
        w = Watch(page)
        sideways = []
        for p in DASH_PAGES:
            visit(page, w, DASH + p, f"dashboard {p} at {width}")
            if page.evaluate("document.documentElement.scrollWidth > window.innerWidth + 1"):
                sideways.append(p)
        check(not sideways, f"no dashboard page scrolls sideways at {width} px", ", ".join(sideways))
        # No speed test runs behind this dashboard, so /speed is the page a
        # parent sees when it is down: still a page of the dashboard.
        r = page.goto(DASH + "/speed", wait_until="networkidle")
        w.take()
        check(r.status == 502 and page.locator('a[href="/"]').count() > 0 and page.locator("h1").count() == 1,
              f"Speed with no speed test says so, with the way back, at {width} px", f"HTTP {r.status}")
        ctx.close()


def parent_controls(browser, after_kid):
    ctx = browser.new_context(viewport={"width": 1280, "height": 900})
    page = ctx.new_page()
    w = Watch(page)
    page.on("dialog", lambda d: d.accept("20") if d.type == "prompt" else d.dismiss())
    page.goto(DASH + "/", wait_until="networkidle")

    if not after_kid:
        print("== the parent's buttons ==")
        n = len(calls())
        page.locator("""button[onclick="act('bonus','Nova','15')"]""").click()
        c = wait_call("genkan bonus", n)
        check(c == "genkan bonus Nova 15", "+15 min reaches the CLI as: genkan bonus Nova 15", str(c))
        page.wait_for_load_state("networkidle")

        give = page.locator(f"""button[onclick="giveBack('{KID}')"]""")
        if check(give.count() == 1, f"{KID}'s out-of-time chip is on the parent's home page"):
            n = len(calls())
            give.click()
            c = wait_call("genkan bonus", n)
            check(c == f"genkan bonus {KID} 20", "giving minutes back asks how many and sends them", str(c))
            page.wait_for_load_state("networkidle")

        n = len(calls())
        page.locator("""button[onclick^="if(confirm('No limits for Nova"]""").click()
        time.sleep(1)
        check(not [c for c in calls()[n:] if "unlimited" in c], "cancelling the no-limits confirm sends nothing")

        before = page.evaluate("document.documentElement.dataset.theme || ''")
        page.locator("button.tbtn").first.click()
        after = page.evaluate("document.documentElement.dataset.theme || ''")
        check(after and after != before, "the light or dark switch changes the theme", f"{before!r} -> {after!r}")
        errs = w.take()
        check(not errs, "the home page buttons run without script errors", "; ".join(errs[:3]))

        # Settings: a level's school-day minutes, through `genkan tier set`.
        page.goto(DASH + "/settings", wait_until="networkidle")
        box = page.locator("#sts_young")
        if check(box.count() == 1, "Settings shows the young level's school-day minutes"):
            cur = box.input_value() or "60"
            new = str(int(cur) + 5 if cur.isdigit() else 65)
            box.fill(new)
            n = len(calls())
            page.locator("""button[onclick="stTierSave('young')"]""").click()
            c = wait_call("genkan tier set young", n)
            check(c == f"genkan tier set young school {new}", f"saving it sends: genkan tier set young school {new}", str(c))

        # Devices: the device nobody has named, given to Nova.
        page.goto(DASH + "/devices", wait_until="networkidle")
        mac = "02:00:00:11:09:01"
        page.fill(f"[id='lbl_{mac}']", "Nova's old tablet")
        nova = page.locator(f"[id='who_{mac}'] option", has_text="Nova")
        if nova.count():
            page.select_option(f"[id='who_{mac}']", nova.first.get_attribute("value"))
        n = len(calls())
        page.locator(f"""button[onclick="assign('{mac}','')"]""").click()
        c = wait_call("genkan assign", n)
        check(c is not None and "Nova" in c and mac in c, "Assign sends the device, the owner and the name to the CLI", str(c))
        errs = w.take()
        check(not errs, "Settings and Devices run without script errors", "; ".join(errs[:3]))
    else:
        print("== the parent approves the child's job ==")
        rid = sql(f"SELECT id FROM children WHERE name='{KID}'")
        cid = sql(f"SELECT id FROM earn_claims WHERE child_id={rid} AND status='pending' ORDER BY id DESC LIMIT 1")
        btn = page.locator(f"""button[onclick="claim({cid},'approve')"]""")
        if check(cid and btn.count() == 1, f"{KID}'s job is waiting on the parent's home page", f"claim {cid!r}"):
            bonus0 = sql(f"SELECT bonus_min FROM time_ledger WHERE child_id={rid} AND day=CURRENT_DATE")
            btn.click()
            page.wait_for_load_state("networkidle")
            time.sleep(1)
            st = sql(f"SELECT status FROM earn_claims WHERE id={cid}")
            bonus1 = sql(f"SELECT bonus_min FROM time_ledger WHERE child_id={rid} AND day=CURRENT_DATE")
            check(st == "approved" and bonus1 != bonus0, "Approve marks it approved and credits the minutes",
                  f"status {st}, bonus {bonus0} -> {bonus1}")
        errs = w.take()
        check(not errs, "approving runs without script errors", "; ".join(errs[:3]))
    ctx.close()


def main():
    with sync_playwright() as pw:
        browser = pw.chromium.launch(headless=E.get("E2E_HEADED") != "1")
        try:
            parent_tour(browser)
            parent_controls(browser, after_kid=False)
            kid_flows(browser)
            parent_controls(browser, after_kid=True)
        finally:
            browser.close()
    print(f"\npassed {passed}, failed {failed}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
