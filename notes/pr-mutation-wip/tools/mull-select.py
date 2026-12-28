# Turns mull-runner's IDE report of a diff-scoped run into the `mutants`
# output: one mutant per changed line, arid code skipped.
#
# Environment: GITHUB_WORKSPACE, GITHUB_OUTPUT, RUNNER_TEMP, LOG (mull.log),
# ARID (one regular expression per line), PRIORITY (Mull mutator ids, best
# first, one per line), MULL_VERSION, CHANGED_LINES, OUT (the JSON to write),
# and the outcomes of the steps before: INSTALL, BUILD_OUTCOME, RUN_OUTCOME.
import json
import os
import re

ws = os.environ.get("GITHUB_WORKSPACE", os.getcwd()).rstrip("/") + "/"
log = os.environ.get("LOG", "mull.log")
out = os.environ.get("OUT", "mull-mutants.json")


def lines(name):
    return [p for p in (x.strip() for x in os.environ.get(name, "").splitlines())
            if p and not p.startswith("#")]


arid = []
for p in lines("ARID"):
    try:
        arid.append(re.compile(p, re.M))
    except re.error as e:
        print(f"::warning::arid pattern {p!r} is not a regular expression: {e}")
priority = lines("PRIORITY") or [
    "cxx_gt_to_ge", "cxx_ge_to_gt", "cxx_lt_to_le", "cxx_le_to_lt",
    "negate_mutator", "cxx_remove_negation",
    "cxx_eq_to_ne", "cxx_ne_to_eq", "cxx_gt_to_le", "cxx_ge_to_lt", "cxx_lt_to_ge", "cxx_le_to_gt",
    "cxx_remove_void_call", "cxx_replace_scalar_call",
    "cxx_and_to_or", "cxx_or_to_and",
    "cxx_add_to_sub", "cxx_sub_to_add", "cxx_mul_to_div", "cxx_div_to_mul", "cxx_rem_to_div",
    "cxx_minus_to_noop",
    "cxx_pre_inc_to_pre_dec", "cxx_post_inc_to_post_dec", "cxx_pre_dec_to_pre_inc",
    "cxx_post_dec_to_post_inc"]

# file:line:col: warning: Survived: Replaced > with >= [cxx_gt_to_ge]
row = re.compile(r"^(?P<file>[^:]+):(?P<line>\d+):(?P<col>\d+): warning: "
                 r"(?P<status>Killed|Survived|Not Covered): (?P<what>.*) \[(?P<op>[a-z_0-9]+)\]$")
found = {}
try:
    text = open(log, encoding="utf-8", errors="replace").read().splitlines()
except OSError:
    text = []
for t in text:
    m = row.match(t)
    if not m:
        continue
    d = m.groupdict()
    f = d["file"][len(ws):] if d["file"].startswith(ws) else d["file"]
    k = (f, int(d["line"]), int(d["col"]), d["op"])
    status = {"Killed": "killed", "Survived": "survived", "Not Covered": "survived"}[d["status"]]
    if k in found:
        # The same mutant in two test binaries: killed if either kills it.
        if status == "killed":
            found[k]["status"] = "killed"
            found[k]["covered"] = True
        continue
    # "Replaced > with >=", "Replaced f(x) with " (a removed call), "Replaced
    # ! with" (a removed negation), or "Replaced with 42" when Mull could not
    # read the source.
    w = re.match(r"^Replaced (?P<orig>.+?) with(?: (?P<repl>.*))?$", d["what"]) or \
        re.match(r"^Replaced with (?P<repl>.*)$", d["what"])
    found[k] = {
        "file": f, "line": int(d["line"]), "col": int(d["col"]), "operator": d["op"],
        "status": status, "covered": d["status"] != "Not Covered",
        "description": d["what"],
        "orig_token": w.groupdict().get("orig") if w else None,
        "repl_token": (w.group("repl") or "").strip() if w else None,
    }
mutants = list(found.values())

sources = {}


def source(f):
    if f not in sources:
        try:
            sources[f] = open(os.path.join(ws, f), encoding="utf-8",
                              errors="replace").read().splitlines()
        except OSError:
            sources[f] = []
    return sources[f]


def arid_reason(m):
    """The pattern that covers the mutant, searched over its line and the
    lines either side, so that `if (!p)` and the `abort();` under it are both
    covered by one allocation-check pattern."""
    src = source(m["file"])
    i = m["line"] - 1
    if not 0 <= i < len(src):
        return None
    lo, hi = max(0, i - 1), min(len(src), i + 2)
    window = "\n".join(src[lo:hi])
    pos = sum(len(src[j]) + 1 for j in range(lo, i)) + m["col"] - 1
    for p in arid:
        g = "arid" if "arid" in p.groupindex else 0
        for hit in p.finditer(window):
            s, e = hit.span(g)
            if s <= pos < max(e, s + 1):
                return f"matches {p.pattern[:60]}"
    return None


def show(m):
    """The line before and after: `if (n > max)` -> `if (n >= max)`."""
    src = source(m["file"])
    line = src[m["line"] - 1] if 0 < m["line"] <= len(src) else ""
    o, r, c = m.get("orig_token"), m.get("repl_token"), m["col"] - 1
    m["source"] = line.strip()
    if o is not None and r is not None and line[c:c + len(o)] == o:
        lead = len(line) - len(line.lstrip())
        m["original"] = line[lead:].rstrip()
        m["replacement"] = (line[:c] + r + line[c + len(o):])[lead:].rstrip()
    else:
        m["original"], m["replacement"] = None, None


kept, dropped = [], []
for m in mutants:
    why = arid_reason(m)
    (dropped if why else kept).append(dict(m, arid=why) if why else m)


def rank(m):
    return priority.index(m["operator"]) if m["operator"] in priority else len(priority)


# All of a line's mutants have run, so the one shown is its most telling
# survivor; a line with none shows its first mutant, killed.
chosen = {}
for m in sorted(kept, key=lambda m: (m["status"] != "survived", rank(m), m["col"])):
    chosen.setdefault((m["file"], m["line"]), m)
picked = sorted(chosen.values(), key=lambda m: (m["file"], m["line"]))
for m in picked:
    show(m)
    m.pop("orig_token", None)
    m.pop("repl_token", None)

error = None
for var, what in (("INSTALL", "clang and Mull could not be installed"),
                  ("BUILD_OUTCOME", "the build with $MULL_CC failed"),
                  ("RUN_OUTCOME", "mull-runner failed")):
    if os.environ.get(var, "success") != "success":
        error = f"{what} ({os.environ.get(var) or 'skipped'}): see the job log"
        break
try:
    seconds = int(open(os.path.join(os.environ.get("RUNNER_TEMP", "."), "mull.seconds")).read())
except (OSError, ValueError):
    seconds = None
result = {
    "tool": "mull", "version": os.environ.get("MULL_VERSION", ""),
    "mutants": picked, "ran": len(mutants), "error": error,
    "changed_lines": int(os.environ.get("CHANGED_LINES") or 0)
    or len({(m["file"], m["line"]) for m in mutants}),
    "arid": [{"file": m["file"], "line": m["line"], "operator": m["operator"],
              "reason": m["arid"]} for m in dropped],
    "seconds": seconds,
}
with open(out, "w", encoding="utf-8") as f:
    json.dump(result, f, indent=1)
s = [m["status"] for m in picked]
print(f"{len(mutants)} mutant(s) on {result['changed_lines']} line(s); {len(dropped)} arid; "
      f"{len(picked)} line(s) kept: {s.count('survived')} with a survivor.")
gh_out = os.environ.get("GITHUB_OUTPUT")
if gh_out:
    with open(gh_out, "a", encoding="utf-8") as f:
        f.write("mutants=" + json.dumps(result, separators=(",", ":")) + "\n")
