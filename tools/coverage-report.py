#!/usr/bin/env python3
"""Turn tools/coverage.sh's raw traces into a coverage report.

    python3 -I tools/coverage-report.py <repo> <out-dir> [--json]

How it counts, so the numbers can be argued with:

BASH (bin/, deploy.sh, tools/*.sh, config/db/load.sh). The unit is a COMMAND,
not a physical line. bash's xtrace reports a command that spans several lines
(a multi-line SQL string, a heredoc, a backslash continuation) at its first
line or its last depending on the command, so lines are grouped into commands
with a small quote/heredoc/paren tracker, and a command counts as run if any
of its lines appears in a trace. Blank lines, comments and lines that are only
structure (then, else, fi, do, done, esac, ;;, braces, case patterns, a bare
function header) are not counted at all.

NODE (dashboard/*.mjs and speedtest/*.mjs). V8's own block coverage. A line counts if it holds
code and the innermost block around its first character ran. Comment-only and
blank lines are not counted.

Release scripts run by test/release-test.sh from its throwaway clone of this
commit are counted against bin/. Neither can see code run inside a container: the gateway's entrypoint and the
portal container are covered only by what the suites prove from outside.
"""
import json, os, re, sys
from collections import defaultdict

STRUCT = re.compile(r"""^\s*(then|else|fi|do|done|esac|;;|\{|\}|\)|in|;;&|;&)\s*(;;)?\s*$""")
FUNC_HDR = re.compile(r"^\s*(function\s+)?[A-Za-z_][A-Za-z0-9_-]*\s*\(\)\s*\{?\s*$")
CASE_PAT = re.compile(r"""^\s*[^()\s"'$`][^()"'`]*\)\s*$""")
FUNC_DEF = re.compile(r"^\s*(?:function\s+)?([A-Za-z_][A-Za-z0-9_-]*)\s*\(\)\s*\{?")

def bash_units(text):
    """[(first_line, last_line, counted)] for each command, 1-based lines."""
    lines = text.split("\n")
    units = []
    stack = []            # "'", '"', "(", "`"
    heredocs = []         # pending delimiters, filled after the line ends
    in_heredoc = None     # (delimiter, strip_tabs)
    start = None
    cont = False
    i = 0
    while i < len(lines):
        ln = lines[i]
        n = i + 1
        if in_heredoc:
            d, strip = in_heredoc
            if (ln.lstrip("\t") if strip else ln) == d:
                in_heredoc = heredocs.pop(0) if heredocs else None
            if not in_heredoc and not stack and not cont:
                units.append((start, n)); start = None
            i += 1; continue
        if start is None:
            start = n
        j = 0; cont = False
        while j < len(ln):
            c = ln[j]
            top = stack[-1] if stack else None
            if top == "'":
                if c == "'": stack.pop()
                j += 1; continue
            if c == "\\":
                if j == len(ln) - 1: cont = True
                j += 2; continue
            if top == '"':
                if c == '"': stack.pop()
                elif c == "$" and ln[j+1:j+2] == "(": stack.append("("); j += 1
                elif c == "`": stack.append("`")
                j += 1; continue
            if top == "`" and c == "`":
                stack.pop(); j += 1; continue
            if c == "#" and (j == 0 or ln[j-1] in " \t;|&("):
                break
            if c == "'": stack.append("'")
            elif c == '"': stack.append('"')
            elif c == "`": stack.append("`")
            elif c == "(": stack.append("(")
            elif c == ")" and top == "(": stack.pop()
            elif c == "<" and ln[j:j+2] == "<<" and ln[j:j+3] != "<<<":
                m = re.match(r"<<(-?)\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2", ln[j:])
                if m:
                    heredocs.append((m.group(3), m.group(1) == "-"))
                    j += m.end(); continue
            j += 1
        if heredocs and not cont:
            in_heredoc = heredocs.pop(0)
            i += 1; continue
        if not stack and not cont:
            units.append((start, n)); start = None
        i += 1
    if start is not None:
        units.append((start, len(lines)))
    out = []
    for a, b in units:
        body = [lines[k - 1] for k in range(a, b + 1)]
        first = body[0]
        stripped = first.strip()
        counted = True
        if not stripped or stripped.startswith("#") or a == 1 and stripped.startswith("#!"):
            counted = False
        elif b == a and (STRUCT.match(first) or FUNC_HDR.match(first) or CASE_PAT.match(first)):
            counted = False
        out.append((a, b, counted))
    return out

def bash_files(repo):
    fs = []
    for d in ("bin",):
        for f in sorted(os.listdir(os.path.join(repo, d))):
            p = os.path.join(repo, d, f)
            if os.path.isfile(p):
                with open(p, "rb") as fh:
                    head = fh.read(64)
                if b"bash" in head.split(b"\n")[0] or f.endswith(".sh"):
                    fs.append(os.path.join(d, f))
    for f in ("deploy.sh", "config/db/load.sh"):
        if os.path.exists(os.path.join(repo, f)): fs.append(f)
    for f in sorted(os.listdir(os.path.join(repo, "tools"))):
        if f.endswith(".sh") and f != "coverage.sh": fs.append("tools/" + f)
    return fs

TRACE = re.compile(r"^\++(/[^|]*)\|(\d+)\|")
CLONE = re.compile(r"^/tmp/genkan-release-test-[^/]+/(?:clone/(.+)|state/[0-9-]+/(genkan-[^/]+))$")

def bash_hits(repo, out):
    hits = defaultdict(set)
    d = os.path.join(out, "bash")
    for f in os.listdir(d):
        with open(os.path.join(d, f), "r", errors="replace") as fh:
            for ln in fh:
                m = TRACE.match(ln)
                if not m: continue
                src = os.path.normpath(m.group(1))
                # test/release-test.sh runs the release scripts from a clone of
                # this commit (and from the snapshot an upgrade takes of them).
                c = CLONE.match(src)
                if c: src = os.path.join(repo, c.group(1) or "bin/" + c.group(2))
                if src.startswith(repo + "/"):
                    hits[os.path.relpath(src, repo)].add(int(m.group(2)))
    return hits

def bash_report(repo, out):
    hits = bash_hits(repo, out)
    rows = []
    for rel in bash_files(repo):
        with open(os.path.join(repo, rel), errors="replace") as fh:
            text = fh.read()
        units = [u for u in bash_units(text) if u[2]]
        h = hits.get(rel, set())
        run = [u for u in units if any(a <= x <= b for x in h for a, b in [(u[0], u[1])])]
        # functions: a definition whose body has any run command
        funcs, fhit = [], []
        lines = text.split("\n")
        for k, ln in enumerate(lines, 1):
            m = FUNC_DEF.match(ln)
            if m and not ln.strip().startswith("#"):
                funcs.append((m.group(1), k))
        ends = [f[1] for f in funcs[1:]] + [len(lines) + 1]
        for (name, k), e in zip(funcs, ends):
            body = [u for u in units if k <= u[0] < e]
            # one-line functions: the header line itself carries the command
            if any(a <= x <= b for x in h for a, b, _ in body) or k in h:
                fhit.append(name)
        rows.append({"file": rel, "units": len(units), "run": len(run),
                     "funcs": len(funcs), "funcs_run": len(fhit),
                     "missed_funcs": sorted(set(n for n, _ in funcs) - set(fhit))})
    return rows

def genkan_verbs(repo, out):
    """Which `genkan <verb>` arms of the main case ran."""
    rel = "bin/genkan"
    with open(os.path.join(repo, rel), errors="replace") as fh:
        lines = fh.read().split("\n")
    h = bash_hits(repo, out).get(rel, set())
    start = None
    for k, ln in enumerate(lines, 1):
        if re.match(r'^case "\$\{1:-\}" in', ln): start = k
    if not start: return [], []
    arms = []
    for k in range(start + 1, len(lines) + 1):
        ln = lines[k - 1]
        if ln.startswith("esac"): break
        m = re.match(r"^  ([a-z][a-z0-9|_-]*)\)", ln)
        if m: arms.append((m.group(1), k))
    ends = [a[1] for a in arms[1:]] + [k]
    ran, missed = [], []
    for (name, a), b in zip(arms, ends):
        (ran if any(a <= x < b for x in h) else missed).append(name)
    return ran, missed

NODE_DIRS = ("dashboard", "speedtest")

def utf16_line_starts(src):
    starts, pos = [], 0
    for ln in src.split("\n"):
        starts.append(pos)
        pos += len(ln.encode("utf-16-le")) // 2 + 1
    return starts

def node_report(repo, out):
    d = os.path.join(out, "node")
    per = defaultdict(list)     # rel -> list of function-coverage lists
    for f in os.listdir(d):
        try:
            data = json.load(open(os.path.join(d, f)))
        except Exception:
            continue
        for sc in data.get("result", []):
            url = sc.get("url", "")
            if not any(url.startswith(f"file://{repo}/{d}/") for d in NODE_DIRS): continue
            rel = url[len("file://" + repo + "/"):]
            if not rel.endswith(".mjs"): continue
            per[rel].append(sc["functions"])
    rows = []
    for rel in sorted(f"{d}/{f}" for d in NODE_DIRS for f in os.listdir(os.path.join(repo, d)) if f.endswith(".mjs")):
        src = open(os.path.join(repo, rel), encoding="utf-8").read()
        lines = src.split("\n")
        starts = utf16_line_starts(src)
        code = []
        inblock = False
        for k, ln in enumerate(lines):
            s = ln.strip()
            if inblock:
                if "*/" in s: inblock = False
                continue
            if not s or s.startswith("//"): continue
            if s.startswith("/*"):
                if "*/" not in s: inblock = True
                continue
            first = len(ln) - len(ln.lstrip())
            code.append((k, starts[k] + len(ln[:first].encode("utf-16-le")) // 2))
        covered = set()
        for funcs in per.get(rel, []):
            ranges = []
            for fn in funcs:
                for r in fn["ranges"]:
                    ranges.append((r["startOffset"], r["endOffset"], r["count"]))
            for k, off in code:
                best = None
                for a, b, c in ranges:
                    if a <= off < b and (best is None or (b - a) <= (best[1] - best[0])):
                        best = (a, b, c)
                if best and best[2] > 0: covered.add(k)
        rows.append({"file": rel, "lines": len(code), "run": len(covered), "loaded": rel in per})
    return rows

def pct(a, b): return f"{100 * a / b:5.1f}%" if b else "   n/a"

def main():
    repo, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2])
    b = bash_report(repo, out); n = node_report(repo, out)
    ran, missed = genkan_verbs(repo, out)
    if "--json" in sys.argv:
        print(json.dumps({"bash": b, "node": n, "verbs_run": ran, "verbs_missed": missed}, indent=1)); return
    suites = os.path.join(out, "suites.txt")
    if os.path.exists(suites):
        print("SUITES (name, exit code, tally, time)")
        print(open(suites).read())
    tu = sum(r["units"] for r in b); tr = sum(r["run"] for r in b)
    tf = sum(r["funcs"] for r in b); tfr = sum(r["funcs_run"] for r in b)
    print(f"BASH  {tr}/{tu} commands {pct(tr, tu)}   {tfr}/{tf} functions {pct(tfr, tf)}")
    for r in sorted(b, key=lambda r: r["file"]):
        print(f"  {r['file']:34} {r['run']:5}/{r['units']:<5} {pct(r['run'], r['units'])}   fn {r['funcs_run']}/{r['funcs']}")
    nl = sum(r["lines"] for r in n); nr = sum(r["run"] for r in n)
    print(f"\nNODE  {nr}/{nl} lines {pct(nr, nl)}")
    for r in n:
        print(f"  {r['file']:34} {r['run']:5}/{r['lines']:<5} {pct(r['run'], r['lines'])}{'' if r['loaded'] else '   (never loaded)'}")
    print(f"\ngenkan verbs run: {len(ran)}/{len(ran) + len(missed)}")
    print("  never run: " + " ".join(missed))

if __name__ == "__main__":
    main()
