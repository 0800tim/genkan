#!/usr/bin/env python3
"""Read every page the way a screen reader and a keyboard meet it.

    python3 -I tools/a11y-check.py <base-url> <path> [<path> ...]

No browser: it fetches each page and reads the HTML that is actually served,
which is what assistive technology gets too. It reports, per page:

  lang         the <html> element has no lang, so a screen reader guesses
  viewport     no <meta name=viewport>, so a phone shows a shrunken desktop page
  title        no <title>
  h1           no <h1>, or a heading that skips a level (h2 then h4)
  label        an <input>, <select> or <textarea> nobody can name: no <label for>,
               no wrapping <label>, no aria-label/aria-labelledby, no title
  button-name  a <button> with no text and no aria-label (an emoji counts as
               text, but is read out by its emoji name, so it is flagged too)
  link-name    an <a href> with no text and no aria-label
  img-alt      an <img> with no alt (alt="" is fine: it says "decorative")
  dup-id       the same id twice, which breaks <label for> and aria references
  click-only   onclick on a div, span, li, td or tr with no role and no
               tabindex: a mouse can use it, a keyboard cannot reach it

It does not judge colour contrast, focus order or anything that needs the page
rendered; those are in the screenshot pass (docs/OPERATIONS.md has how).
Exit code 1 if any page has a finding.
"""
import re, sys, urllib.request
from html.parser import HTMLParser

EMOJI = re.compile("[\U0001F000-\U0001FAFF☀-➿⬀-⯿️‍]")
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}

class Page(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.lang = self.viewport = self.title = False
        self.headings, self.ids, self.fors, self.controls = [], {}, set(), []
        self.findings = []
        self.stack = []          # open elements: [tag, attrs, text, has_img_alt]
        self.label_depth = 0
        self.in_script = 0
    def handle_starttag(self, tag, attrs):
        a = {k: (v or "") for k, v in attrs}
        if tag in ("script", "style"): self.in_script += 1
        if tag == "html" and a.get("lang"): self.lang = True
        if tag == "meta" and a.get("name") == "viewport": self.viewport = True
        if tag == "title": self.title = True
        if re.fullmatch(r"h[1-6]", tag): self.headings.append(int(tag[1]))
        if a.get("id"): self.ids[a["id"]] = self.ids.get(a["id"], 0) + 1
        if tag == "label":
            self.label_depth += 1
            if a.get("for"): self.fors.add(a["for"])
        if tag in ("input", "select", "textarea"):
            t = a.get("type", "text").lower()
            if not (tag == "input" and t in ("hidden", "submit", "button", "reset", "image")):
                named = bool(a.get("aria-label") or a.get("aria-labelledby") or a.get("title") or self.label_depth)
                self.controls.append((a.get("id"), named, a.get("name") or a.get("id") or tag))
        if tag == "img" and "alt" not in a:
            self.findings.append(("img-alt", a.get("src", "")[:60]))
        if a.get("onclick") and tag in ("div", "span", "li", "td", "tr", "p") and not a.get("role") and "tabindex" not in a:
            self.findings.append(("click-only", f"<{tag}> {a.get('onclick')[:50]}"))
        for el in self.stack:
            if tag == "img" and a.get("alt"): el[3] = True
            if tag == "svg" and (a.get("aria-label") or a.get("role") == "img"): el[3] = True
        if tag not in VOID:
            self.stack.append([tag, a, "", False])
    def handle_endtag(self, tag):
        if tag in ("script", "style"): self.in_script = max(0, self.in_script - 1)
        if tag == "label": self.label_depth = max(0, self.label_depth - 1)
        for i in range(len(self.stack) - 1, -1, -1):
            if self.stack[i][0] == tag:
                el = self.stack.pop(i)
                text = re.sub(r"\s+", " ", el[2]).strip()
                if i > 0: self.stack[i - 1][2] += " " + el[2]; self.stack[i - 1][3] = self.stack[i - 1][3] or el[3]
                self.check(el[0], el[1], text, el[3])
                break
    def handle_data(self, data):
        if self.in_script: return
        if self.stack: self.stack[-1][2] += data
    def check(self, tag, a, text, has_alt):
        named = a.get("aria-label") or a.get("aria-labelledby") or a.get("title")
        if tag == "button" and not named:
            if not text and not has_alt: self.findings.append(("button-name", "(empty)"))
            elif not EMOJI.sub("", text).strip(): self.findings.append(("button-name", f"emoji only: {text}"))
        if tag == "a" and a.get("href") and not named and not text and not has_alt:
            self.findings.append(("link-name", a.get("href")[:60]))

def audit(html):
    p = Page(); p.feed(html); p.close()
    f = list(p.findings)
    if not p.lang: f.append(("lang", "<html> has no lang"))
    if not p.viewport: f.append(("viewport", "no <meta name=viewport>"))
    if not p.title: f.append(("title", "no <title>"))
    if 1 not in p.headings: f.append(("h1", "no <h1>"))
    for x, y in zip(p.headings, p.headings[1:]):
        if y > x + 1: f.append(("h1", f"h{x} then h{y}")); break
    for i, n in p.ids.items():
        if n > 1: f.append(("dup-id", f"{i} x{n}"))
    for cid, named, what in p.controls:
        if not named and not (cid and cid in p.fors): f.append(("label", what))
    return f

def main():
    if len(sys.argv) < 3:
        print(__doc__); sys.exit(2)
    base, bad = sys.argv[1].rstrip("/"), 0
    for path in sys.argv[2:]:
        try:
            html = urllib.request.urlopen(base + path, timeout=30).read().decode("utf-8", "replace")
        except Exception as e:
            print(f"  ERR   {path}: {e}"); bad += 1; continue
        f = audit(html)
        if not f: print(f"  ok    {path}"); continue
        bad += 1
        kinds = {}
        for k, d in f: kinds.setdefault(k, []).append(d)
        print(f"  {len(f):>3}   {path}")
        for k, ds in sorted(kinds.items()):
            uniq = list(dict.fromkeys(ds))
            print(f"        {k:<12} {len(ds):>3}  e.g. {'; '.join(uniq[:3])}")
    sys.exit(1 if bad else 0)

if __name__ == "__main__":
    main()
