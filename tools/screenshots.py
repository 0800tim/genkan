#!/usr/bin/env python3
"""Screenshot every dashboard and portal page at phone and laptop widths.

    python3 tools/screenshots.py <dashboard-url> <portal-url> <child> <out-dir>

    e.g. after starting the demo pair the way test/a11y-test.sh does:
    python3 tools/screenshots.py http://127.0.0.1:29899 http://127.0.0.1:29890 Piper shots/

Takes each page at 390 px wide (a phone) and 1280 px (a laptop), full page,
in light and dark, and writes <out-dir>/<page>-<width>-<scheme>.png. Point it
at DEV servers only (demo mode, a throwaway database), never the household's
dashboard: a page here is loaded, not clicked, but the household's is not
something to aim a robot at.

Needs Playwright with Chromium (`pip install playwright && playwright install
chromium`). Run it as `python3 -E -P tools/screenshots.py ...`, not `-I`,
which leaves out a `pip install --user` Playwright. A browser is heavy: one
page at a time, and closed afterwards, which this does. It ran on the development box on
2026-10-20 with about 8 GB free; check `free -h` first.

What to look for, because the HTML checks in tools/a11y-check.py cannot:
text that is too faint against its background, anything cut off or scrolling
sideways at 390, buttons smaller than a fingertip, and the focus ring when
you tab through (run with --headed to see that).
"""
import os, sys

DASH = ["/", "/live", "/week", "/trends", "/analytics", "/earn", "/devices", "/family",
        "/settings", "/notify", "/system"]
PORTAL = ["/", "/me", "/learn", "/hub", "/badges"]

def main():
    if len(sys.argv) < 5:
        print(__doc__); sys.exit(2)
    dash, portal, child, out = sys.argv[1].rstrip("/"), sys.argv[2].rstrip("/"), sys.argv[3], sys.argv[4]
    headed = "--headed" in sys.argv
    from playwright.sync_api import sync_playwright
    os.makedirs(out, exist_ok=True)
    pages = [("dash" + (p.replace("/", "-") if p != "/" else "-home"), dash + p) for p in DASH]
    pages.append(("dash-kid", f"{dash}/kid/{child.lower()}"))
    pages += [("portal" + (p.replace("/", "-") if p != "/" else "-home"), f"{portal}{p}?kid={child}") for p in PORTAL]
    with sync_playwright() as pw:
        browser = pw.chromium.launch(headless=not headed)
        try:
            for width in (390, 1280):
                for scheme in ("light", "dark"):
                    # Reduced motion: the wordmark builds itself in a cascade,
                    # and a picture taken mid-cascade shows a garbled "GI".
                    ctx = browser.new_context(viewport={"width": width, "height": 900}, color_scheme=scheme,
                                              device_scale_factor=2 if width == 390 else 1,
                                              reduced_motion="reduce")
                    page = ctx.new_page()
                    for name, url in pages:
                        page.goto(url, wait_until="networkidle", timeout=30000)
                        wide = page.evaluate("document.documentElement.scrollWidth > window.innerWidth + 1")
                        path = os.path.join(out, f"{name}-{width}-{scheme}.png")
                        page.screenshot(path=path, full_page=True)
                        print(f"{'SIDEWAYS ' if wide else ''}{path}")
                    ctx.close()
        finally:
            browser.close()

if __name__ == "__main__":
    main()
