#!/usr/bin/env python3
"""The kids' portal for young readers, measured from what it serves. No browser.

    python3 -I tools/portal-a11y.py contrast <base-url> <path> [<path> ...]
    python3 -I tools/portal-a11y.py targets  <base-url> <path> [<path> ...]
    python3 -I tools/portal-a11y.py reading  <base-url> [--max N] <path> [<path> ...]
    python3 -I tools/portal-a11y.py banks    <portal/quizzes dir>

contrast   every piece of text on the page, its colour composited through every
           translucent layer and every opacity above it, down to the body's
           gradient, at BOTH ends of the gradient. WCAG 2.2 1.4.3: 4.5:1, or
           3:1 for large text (24px, or 18.66px bold).
targets    every control a child taps (links, buttons, a label round a radio,
           select, summary), its height estimated from font size, line height,
           padding and border. A flex item takes the height of its row. Fails
           under 44px, the size a seven year old's finger needs (WCAG 2.5.5,
           AAA; 2.5.8's 24px is the floor). A link inside a sentence is listed,
           not failed: WCAG exempts it, and it is text, not a button.
reading    the page's own words (not the quiz content), Flesch-Kincaid grade,
           reported as an NZ school year (US grade + 1), with the hardest
           sentences. A report, unless --max N is given: then any sentence
           above NZ Year N fails. Anything inside an element with the class
           "grownups" (a "For grown-ups" fold) is a parent's, and skipped.
banks      each quiz bank's prompts and explanations against the bank's own
           year band. A report.

Exit code 1 if contrast or targets found a failure.

HOW FAR TO TRUST IT. It is a small CSS engine, not a browser: it matches the
selector forms the portal uses (tag, .class, [attr=value], descendant and
child), applies them by specificity and order, and skips rules that only apply
on hover, focus, :has() or a pseudo-element. Heights are estimates: text that
wraps onto two lines is taller than this thinks, never shorter, so a pass here
is a pass. Widths are not checked. The screenshot pass (tools/screenshots.py,
on a machine with a browser) is still the check of what a child sees.
"""
import html, json, os, re, sys, urllib.request
from html.parser import HTMLParser

# ---- colour -------------------------------------------------------------------
NAMED = {"white": (255, 255, 255, 1.0), "black": (0, 0, 0, 1.0), "transparent": (0, 0, 0, 0.0)}

def parse_colour(s):
    s = s.strip().lower()
    if s in NAMED: return NAMED[s]
    m = re.fullmatch(r"#([0-9a-f]{3,8})", s)
    if m:
        h = m.group(1)
        if len(h) in (3, 4): h = "".join(c * 2 for c in h)
        r, g, b = int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16)
        a = int(h[6:8], 16) / 255 if len(h) == 8 else 1.0
        return (r, g, b, a)
    m = re.fullmatch(r"rgba?\(([^)]*)\)", s)
    if m:
        p = [x.strip() for x in re.split(r"[,\s/]+", m.group(1)) if x.strip()]
        r, g, b = (float(x) for x in p[:3])
        a = float(p[3].rstrip("%")) / (100 if p[3].endswith("%") else 1) if len(p) > 3 else 1.0
        return (r, g, b, a)
    return None

def colours_in(s):
    return [c for c in (parse_colour(t) for t in re.findall(r"#[0-9a-fA-F]{3,8}|rgba?\([^)]*\)|\b(?:white|black|transparent)\b", s)) if c]

def over(top, below):           # top (r,g,b,a) composited over opaque below (r,g,b)
    a = top[3]
    return tuple(top[i] * a + below[i] * (1 - a) for i in range(3))

def mix(a, b, t):                # t of a, 1-t of b
    return tuple(a[i] * t + b[i] * (1 - t) for i in range(3))

def lum(c):
    def ch(v):
        v /= 255
        return v / 12.92 if v <= 0.03928 else ((v + 0.055) / 1.055) ** 2.4
    r, g, b = (ch(x) for x in c)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b

def ratio(a, b):
    la, lb = sorted((lum(a), lum(b)), reverse=True)
    return (la + 0.05) / (lb + 0.05)

# ---- css ----------------------------------------------------------------------
def parse_css(text):
    text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
    rules, order = [], 0
    # Drop @keyframes and @media blocks: the portal's own rules are top level.
    while True:
        m = re.search(r"@(keyframes|media)[^{]*\{", text)
        if not m: break
        i, depth = m.end(), 1
        while i < len(text) and depth:
            depth += {"{": 1, "}": -1}.get(text[i], 0); i += 1
        text = text[:m.start()] + text[i:]
    for sel, body in re.findall(r"([^{}]+)\{([^{}]*)\}", text):
        decls = {}
        for d in body.split(";"):
            if ":" in d:
                k, v = d.split(":", 1); decls[k.strip().lower()] = v.strip()
        for s in sel.split(","):
            s = s.strip()
            if not s or re.search(r":(hover|focus|focus-visible|focus-within|has|checked|active|visited)|::|:last|:first|:nth", s):
                continue
            rules.append((s, decls, order)); order += 1
    return rules

def compound_parts(c):
    tag = re.match(r"^[a-z][a-z0-9]*", c)
    return (tag.group(0) if tag else None, re.findall(r"\.([\w-]+)", c),
            re.findall(r"\[([\w-]+)(?:=([\w-]+))?\]", c))

def matches_compound(el, c):
    tag, classes, attrs = compound_parts(c)
    if tag and el.tag != tag: return False
    if any(k not in el.classes for k in classes): return False
    for k, v in attrs:
        if k not in el.attrs or (v and el.attrs.get(k) != v): return False
    return True

def matches(el, sel):
    toks = re.findall(r">|[^\s>]+", sel)
    def rec(e, i):
        if not matches_compound(e, toks[i]): return False
        if i == 0: return True
        if toks[i - 1] == ">":
            return e.parent is not None and rec(e.parent, i - 2)
        p = e.parent
        while p is not None:
            if rec(p, i - 1): return True
            p = p.parent
        return False
    return rec(el, len(toks) - 1)

def specificity(sel):
    comps = [t for t in re.findall(r">|[^\s>]+", sel) if t != ">"]
    a = sum(len(compound_parts(c)[1]) + len(compound_parts(c)[2]) for c in comps)
    b = sum(1 for c in comps if compound_parts(c)[0])
    return (a, b)

# ---- html ---------------------------------------------------------------------
VOID = {"area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "source", "track", "wbr"}
class El:
    def __init__(self, tag, attrs, parent):
        self.tag, self.parent, self.children, self.texts = tag, parent, [], []
        self.attrs = {k: (v or "") for k, v in attrs}
        self.classes = set(self.attrs.get("class", "").split())
        self.style = {}

class Tree(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.root = El("html", [], None); self.cur = self.root; self.css = []; self.skip = 0
    def handle_starttag(self, tag, attrs):
        if tag in ("style", "script", "svg"):
            self.skip += 1; self._t = tag
            if tag != "style": return
        if self.skip and tag != "style": return
        # The portal's pages never write <body>; a browser makes one the moment
        # anything that belongs in it appears, and body{...} styles that one.
        if tag == "body": self.body = True
        elif not getattr(self, "body", False) and tag not in ("html", "head", "meta", "title", "link", "style", "script", "base"):
            b = El("body", [], self.cur); self.cur.children.append(b); self.cur = b; self.body = True
        el = El(tag, attrs, self.cur); self.cur.children.append(el)
        if tag not in VOID: self.cur = el
    def handle_endtag(self, tag):
        if tag in ("style", "script", "svg"):
            self.skip = max(0, self.skip - 1)
            if tag != "style": return
        if self.skip: return
        e = self.cur
        while e is not None and e.tag != tag: e = e.parent
        if e is not None and e.parent is not None: self.cur = e.parent
    def handle_data(self, d):
        if self.cur.tag == "style": self.css.append(d); return
        if self.skip: return
        if d.strip(): self.cur.texts.append(d)

UA = {  # what a browser does before any rule, for the elements the portal uses
    "h1": {"font-size": "2em", "font-weight": "700"}, "h2": {"font-size": "1.5em", "font-weight": "700"},
    "b": {"font-weight": "700"}, "strong": {"font-weight": "700"}, "small": {"font-size": "0.833em"},
    "a": {"color": "#0000ee", "display": "inline"}, "button": {"color": "#000", "background": "#efefef",
    "display": "inline-block", "padding": "1px 6px", "font-size": "13.33px"},
    "select": {"color": "#000", "background": "#fff", "display": "inline-block", "font-size": "13.33px"},
    "input": {"display": "inline-block"}, "summary": {"display": "block"}, "label": {"display": "inline"},
    "span": {"display": "inline"}, "small": {"display": "inline", "font-size": "0.833em"}, "code": {"display": "inline"},
    "s": {"display": "inline"}, "i": {"display": "inline"}, "em": {"display": "inline"}, "b": {"display": "inline", "font-weight": "700"},
}

def styles(tree):
    rules = parse_css("\n".join(tree.css))
    def walk(el):
        decls = dict(UA.get(el.tag, {}))
        hits = sorted((specificity(s), o, d) for s, d, o in rules if matches(el, s))
        for _, _, d in hits:
            if "font" in d:      # the shorthand resets what it covers
                for k in ("font-size", "font-weight"): decls.pop(k, None)
            decls.update(d)
        for d in el.attrs.get("style", "").split(";"):
            if ":" in d:
                k, v = d.split(":", 1); decls[k.strip().lower()] = v.strip()
        el.style = decls
        for c in el.children: walk(c)
    walk(tree.root)

def px(v, base):
    v = v.strip()
    m = re.match(r"([\d.]+)(px|em|rem|%)?$", v)
    if not m: return None
    n, u = float(m.group(1)), m.group(2) or "px"
    return n * base if u in ("em", "rem") else n * base / 100 if u == "%" else n

def font_of(el, inherited_size, inherited_weight):
    st, size, weight = el.style, inherited_size, inherited_weight
    if "font" in st:
        m = re.search(r"(?:(\d{3}|bold)\s+)?([\d.]+(?:px|em))", st["font"])
        if m:
            if m.group(1): weight = 700 if m.group(1) == "bold" else int(m.group(1))
            size = px(m.group(2), inherited_size) or size
    if "font-size" in st: size = px(st["font-size"], inherited_size) or size
    if "font-weight" in st:
        w = st["font-weight"]; weight = 700 if w == "bold" else 400 if w == "normal" else int(w) if w.isdigit() else weight
    return size, weight

def background_of(el):
    for k in ("background-color", "background"):
        if k in el.style:
            cs = colours_in(el.style[k])
            if "gradient" in el.style[k]: return cs or None
            if cs: return [cs[0]]
    return None

# ---- the three checks -----------------------------------------------------------
def walk_text(tree):
    """Yield (element, text, ends) where ends is [(text_rgb, surface_rgb), ...]
    for each end of the page gradient."""
    out = []
    def rec(el, chain, size, weight):
        size, weight = font_of(el, size, weight)
        chain = chain + [el]
        if el.texts:
            out.append((el, " ".join(t.strip() for t in el.texts), chain, size, weight))
        for c in el.children: rec(c, chain, size, weight)
    rec(tree.root, [], 16.0, 400)
    return out

def composite(chain):
    """For each end of the page gradient: the text colour and the surface it sits on, as seen."""
    page = None
    for e in chain:
        bg = background_of(e)
        if bg and len(bg) >= 2: page = bg; break
    ends = [(c[0], c[1], c[2]) for c in (page or [(255, 255, 255, 1.0)])]
    colour = (0, 0, 0, 1.0)
    for e in chain:
        if "color" in e.style:
            c = parse_colour(e.style["color"]) or (colours_in(e.style["color"]) or [None])[0]
            if c: colour = c
    res = []
    for end in ends:
        # Pre-opacity surfaces, outermost first, and the backdrop each element sits on.
        surface, backdrops = end, []
        for e in chain:
            backdrops.append(surface)
            bg = background_of(e)
            if bg and len(bg) == 1: surface = over(bg[0], surface)
        text = over(colour, surface)
        surf = surface
        for e, below in reversed(list(zip(chain, backdrops))):
            o = e.style.get("opacity")
            if o:
                o = float(o)
                text, surf = mix(text, below, o), mix(surf, below, o)
        res.append((text, surf))
    return res

INTERACTIVE = ("a", "button", "select", "summary")

def is_interactive(el):
    if el.tag == "a" and "href" in el.attrs: return True
    if el.tag in ("button", "select", "summary"): return True
    if el.tag == "input" and el.attrs.get("type") not in ("hidden", "radio", "checkbox"): return True
    if el.tag == "label" and any(c.tag == "input" for c in el.children): return True
    return False

def est_height(el, size):
    st = el.style
    lh = st.get("line-height", "1.2")
    lhpx = px(lh, size) if re.search(r"px|em", lh) else (float(lh) * size if re.fullmatch(r"[\d.]+", lh) else 1.2 * size)
    content = lhpx
    for c in el.children:            # an emoji or a bigger child can make the line taller
        cs, _ = font_of(c, size, 400)
        content = max(content, cs * 1.2)
    pt = pb = 0.0
    if "padding" in st:
        p = st["padding"].split()
        pt = px(p[0], size) or 0; pb = px(p[2] if len(p) > 2 else p[0], size) or 0
    pt = px(st.get("padding-top", str(pt)), size) or pt
    pb = px(st.get("padding-bottom", str(pb)), size) or pb
    border = 2.0 if re.search(r"\b\d+px solid|\b\d+px dashed", st.get("border", "")) else 0.0
    h = content + pt + pb + border
    for k in ("min-height", "height"):
        if k in st and px(st[k], size): h = max(h, px(st[k], size))
    return h

def targets(tree):
    out = []
    def rec(el, size):
        size, _ = font_of(el, size, 400)
        if is_interactive(el):
            disp = el.style.get("display", "inline")
            # Exempt only a link inside a sentence: its parent carries other
            # words beside it. A lone "Back" in its own paragraph is a button
            # to a child, whatever its CSS display says.
            in_sentence = el.parent is not None and bool("".join(el.parent.texts).strip())
            inline = disp == "inline" and in_sentence
            h = est_height(el, size)
            p = el.parent
            if p is not None and p.style.get("display") == "flex" and p.style.get("align-items", "stretch") == "stretch" \
               and "column" not in p.style.get("flex-direction", ""):
                h = max([h] + [est_height(s, size) for s in p.children])
            label = re.sub(r"\s+", " ", " ".join(alltext(el)))[:50] or el.attrs.get("aria-label", el.tag)
            out.append((el, label, h, inline))
        for c in el.children: rec(c, size)
    rec(tree.root, 16.0)
    return out

def alltext(el):
    yield from el.texts
    for c in el.children: yield from alltext(c)

def load(base, path):
    # A page that only exists after a POST (a quiz result) is saved to a file
    # by the caller and passed as its path.
    if not path.startswith("/") or os.path.isfile(path):
        body = open(path, encoding="utf-8", errors="replace").read()
    else:
        req = urllib.request.Request(base + path, headers={"User-Agent": "genkan-portal-a11y"})
        body = urllib.request.urlopen(req, timeout=30).read().decode("utf-8", "replace")
    t = Tree(); t.feed(body); t.close()
    styles(t)
    return t

def describe(el):
    bits = []
    e = el
    while e is not None and e.tag != "html" and len(bits) < 3:
        bits.append(e.tag + "".join("." + c for c in sorted(e.classes)))
        e = e.parent
    return " < ".join(bits)

# ---- reading level -------------------------------------------------------------
def syllables(w):
    w = re.sub(r"[^a-z]", "", w.lower())
    if not w: return 0
    if len(w) <= 3: return 1
    w = re.sub(r"(?:[^laeiouy]es|ed|[^laeiouy]e)$", "", w)
    w = re.sub(r"^y", "", w)
    return max(1, len(re.findall(r"[aeiouy]{1,2}", w)))

def sentences(text, least=3):
    return [s.strip() for s in re.split(r"(?<=[.!?])\s+|\n+", text) if len(re.findall(r"[A-Za-z']+", s)) >= least]

def fk(sents):
    words = [w for s in sents for w in re.findall(r"[A-Za-z']+", s)]
    if not words or not sents: return None
    return 0.39 * len(words) / len(sents) + 11.8 * sum(map(syllables, words)) / len(words) - 15.59

def sent_grade(s): return fk([s]) or 0

# ---- main ----------------------------------------------------------------------
def main():
    if len(sys.argv) < 3: print(__doc__); sys.exit(2)
    mode = sys.argv[1]
    if mode == "banks":
        d = sys.argv[2]
        print(f"  {'bank':34} {'years':>7} {'prompts':>8} {'explain':>8}  (NZ year, Flesch-Kincaid grade + 1)")
        for f in sorted(os.listdir(d)):
            if not f.endswith(".json"): continue
            b = json.load(open(os.path.join(d, f)))
            qs = b.get("questions", [])
            p = fk([q.get("prompt", "") for q in qs if len(q.get("prompt", "").split()) >= 3])
            e = fk([s for q in qs for s in sentences(q.get("explanation", ""))])
            yt = b.get("year_to")
            flag = "  HARDER than its years" if e and yt and e + 1 > yt + 2 else ""
            print(f"  {b.get('id', f):34} {str(b.get('year_from'))+'-'+str(yt):>7} {(p or 0)+1:8.1f} {(e or 0)+1:8.1f}{flag}")
        return
    base, paths, bad = sys.argv[2].rstrip("/"), sys.argv[3:], 0
    maxyear = None
    if paths[:1] == ["--max"]:
        maxyear, paths = float(paths[1]), paths[2:]
    for path in paths:
        t = load(base, path)
        if mode == "contrast":
            fails, seen = [], set()
            for el, text, chain, size, weight in walk_text(t):
                large = size >= 24 or (size >= 18.66 and weight >= 700)
                need = 3.0 if large else 4.5
                worst = min(ratio(tx, sf) for tx, sf in composite(chain))
                if worst < need:
                    key = (describe(el), round(worst, 2))
                    if key in seen: continue
                    seen.add(key)
                    fails.append(f"        {worst:4.2f}:1 (needs {need}) {size:.0f}px  {describe(el)}  \"{text[:40]}\"")
            print(f"  {'ok  ' if not fails else 'FAIL'}  {path}  contrast" + ("" if not fails else f": {len(fails)}"))
            for f in fails: print(f)
            bad += bool(fails)
        elif mode == "targets":
            fails, inl = [], []
            for el, label, h, inline in targets(t):
                if inline:
                    p = el.parent
                    inl.append(f"        inline link {h:4.0f}px  \"{label}\"")
                    continue
                if h < 44:
                    fails.append(f"        {h:4.0f}px  {describe(el)}  \"{label}\"")
            print(f"  {'ok  ' if not fails else 'FAIL'}  {path}  targets" + ("" if not fails else f": {len(fails)} under 44px"))
            for f in sorted(set(fails)): print(f)
            for f in sorted(set(inl))[:5]: print(f)
            bad += bool(fails)
        elif mode == "reading":
            text = []
            for el, tx, chain, size, weight in walk_text(t):
                if any(e.tag in ("label", "code") or {"q", "s-q", "mq", "grownups"} & e.classes for e in chain): continue
                text.append(tx)
            # Each element's words on their own line: a button and the heading
            # after it are not one sentence, whatever the markup runs together.
            # Six words or more: a title such as "Canada, Elementary and
            # Secondary" scores as Year 25 on its long words alone, which says
            # nothing about how hard the page is to read.
            sents = sentences("\n".join(text), 6)
            g = fk(sents)
            print(f"  {path}: NZ Year {((g or 0) + 1):.1f} over {len(sents)} sentences")
            for s in sorted(sents, key=sent_grade, reverse=True)[:4]:
                print(f"        Year {sent_grade(s) + 1:4.1f}  {s[:110]}")
            if maxyear is not None:
                over = [s for s in sents if sent_grade(s) + 1 > maxyear]
                if over:
                    bad += 1
                    print(f"  FAIL  {path}: {len(over)} sentence(s) above Year {maxyear:g}")
    sys.exit(1 if bad else 0)

if __name__ == "__main__":
    main()
