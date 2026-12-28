# Posts the surviving mutants of a pull request as one review, and writes the
# job summary. Never fails the job: an error is a warning and a summary line.
#
# Environment: GH_TOKEN, REPO, PR, HEAD_SHA, RUN_URL, RESULTS (the mutation
# jobs' `mutants` outputs, as a JSON array of strings), MAX_COMMENTS,
# CAN_WRITE ("false" for a fork's pull request), GITHUB_STEP_SUMMARY.
import hashlib
import json
import os
import re
import subprocess
import sys

MARKER = "r-actions:mutation"
BOT = "github-actions[bot]"

# Why a survivor matters, by the kind of change. The first that matches the
# operator wins; Mull's ids start with cxx_, mutator's are bare.
HINTS = [
    (r"boundary|_gt_to_ge|_ge_to_gt|_lt_to_le|_le_to_lt",
     "A test at the boundary would catch it."),
    (r"cond_negate|negate_mutator",
     "A test that takes the other branch here would catch it."),
    (r"not_remove|remove_negation",
     "No test notices the negation removed."),
    (r"logic_swap|and_or_operand",
     "A test where only one side of the condition holds would catch it."),
    (r"named_arg_drop",
     "No test notices the argument's default being used instead."),
    (r"return_null|replace_scalar_call",
     "No test checks this value."),
    (r"stmt_delete|remove_void_call",
     "No test notices it gone."),
    (r"rel_swap|_eq_to_ne|_ne_to_eq|_gt_to_le|_ge_to_lt|_lt_to_ge|_le_to_gt",
     "No test notices the comparison reversed."),
    (r"bool_flip",
     "No test runs this with the other value."),
    (r"fun_swap",
     "No test tells the two functions apart here."),
    (r"arith|_add_to_|_sub_to_|_mul_to_|_div_to_|_rem_to_|minus_to_noop",
     "No test checks the result of this arithmetic."),
    (r"inc_to|dec_to",
     "No test checks where this count ends up."),
    (r"error_handling",
     "No test reaches the error this handles."),
    (r"na_replace|const_null|_const$",
     "No test checks this value."),
]


def warn(msg):
    print(f"::warning::{msg}")


def gh(*args, data=None):
    """`gh api`, with a JSON body on stdin. Returns the parsed reply."""
    cmd = ["gh", "api", *args]
    if data is not None:
        cmd += ["--input", "-"]
    p = subprocess.run(cmd, input=json.dumps(data) if data is not None else None,
                       capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError(f"gh api {' '.join(args)}: {p.stderr.strip() or p.stdout.strip()}")
    out = p.stdout.strip()
    return json.loads(out) if out else None


def flat(pages):
    return [x for page in pages for x in page] if pages else []


def code(text, limit=80):
    """Inline code that survives any backticks inside it."""
    text = re.sub(r"\s+", " ", text or "").strip()
    if len(text) > limit:
        text = text[:limit - 1] + "\u2026"
    if not text:
        return "nothing"
    ticks = "`" * (max((len(m) for m in re.findall(r"`+", text)), default=0) + 1)
    pad = " " if text.startswith("`") or text.endswith("`") else ""
    return f"{ticks}{pad}{text}{pad}{ticks}"


def key_of(tool, m):
    # What makes two runs' mutants the same: not the line number, which an
    # edit above moves, but the code on the line and the change made to it.
    raw = "\x1f".join([tool, m.get("file", ""), m.get("operator", "") or "",
                       m.get("original") or "", m.get("replacement") or "",
                       re.sub(r"\s+", " ", m.get("source") or "").strip()])
    return hashlib.sha1(raw.encode()).hexdigest()[:16]


def hint(m):
    if m.get("covered") is False:
        return "No test runs this line."
    op = m.get("operator") or ""
    for pattern, text in HINTS:
        if re.search(pattern, op):
            return text
    return "A test that checks what this line does would catch it."


def describe(m):
    """One sentence: what changed, and that no test noticed."""
    orig, repl = m.get("original"), m.get("replacement")
    if m.get("deleted") or (orig and repl == ""):
        what = f"Deleting {code(orig)}"
    elif orig and repl is not None:
        what = f"{code(orig)} \u2192 {code(repl)}"
    else:
        what = m.get("description") or m.get("operator") or "This mutant"
    return f"{what} survived: no test failed. {hint(m)}"


def comment_body(tool, m, key):
    label = {"mull": "Mull", "mutator": "mutator"}.get(tool, tool)
    meta = json.dumps({"k": key, "tool": tool, "op": m.get("operator"),
                       "file": m.get("file"), "line": m.get("line"),
                       "orig": m.get("original"), "repl": m.get("replacement")},
                      separators=(",", ":"))
    # `--` cannot appear inside an HTML comment.
    meta = meta.replace("--", "-\\u002d")
    return (f"{describe(m)}\n\n<sub>Mutation testing ({label}, `{m.get('operator')}`). "
            f"Not a failure: a change to this line that the tests let through.</sub>\n"
            f"<!-- {MARKER} {meta} -->")


def diff_lines(repo, pr):
    """The lines a review comment can sit on: the new side of every hunk of
    the pull request's diff. None when the diff cannot be read."""
    try:
        files = flat(gh(f"repos/{repo}/pulls/{pr}/files?per_page=100", "--paginate", "--slurp"))
    except Exception as e:  # noqa: BLE001
        warn(f"could not read the pull request's diff: {e}")
        return None
    ok = set()
    for f in files:
        n = None
        for t in (f.get("patch") or "").splitlines():
            h = re.match(r"^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@", t)
            if h:
                n = int(h.group(1))
            elif n is not None and not t.startswith(("-", "\\")):
                ok.add((f.get("filename"), n))
                n += 1
    return ok


def parse_meta(body):
    m = re.search(rf"<!-- {MARKER} (\{{.*?\}}) -->", body or "", re.S)
    if not m:
        return None
    try:
        return json.loads(m.group(1))
    except ValueError:
        return None


def main():
    summary = []
    say = summary.append
    # toJSON(needs.*.outputs.mutants): an array of strings, each one job's
    # JSON, or empty for a job that skipped.
    results = []
    raw = os.environ.get("RESULTS", "").strip()
    try:
        docs = json.loads(raw) if raw else []
    except ValueError as e:
        warn(f"unreadable mutation results: {e}")
        docs = []
    for doc in docs if isinstance(docs, list) else [docs]:
        try:
            doc = json.loads(doc) if isinstance(doc, str) and doc.strip() else doc
        except ValueError as e:
            warn(f"unreadable mutation results: {e}")
            continue
        if isinstance(doc, dict):
            results.append(doc)
    if not results:
        print("No mutation results: nothing ran (a documentation-only change, or a skip).")
        return summary

    say("## Mutation testing of the changed lines")
    say("")
    survivors, current = [], {}
    rank = 0
    # Mull runs every mutant of a changed line and keeps the line's most
    # telling one; mutator runs one a line. So the counts are of lines.
    say("| Tool | Changed lines | Mutants run | Lines killed | Lines survived | Arid mutants skipped | Seconds |")
    say("|:-----|--------------:|------------:|-------------:|---------------:|---------------------:|--------:|")
    for r in results:
        tool = r.get("tool", "?")
        ms = r.get("mutants") or []
        st = [m.get("status") for m in ms]
        say(f"| {tool} {r.get('version', '')} | {r.get('changed_lines', 0)} | {r.get('ran', len(ms))} | "
            f"{sum(s in ('killed', 'timeout') for s in st)} | {st.count('survived')} | "
            f"{len(r.get('arid') or [])} | {'' if r.get('seconds') is None else r['seconds']} |")
        for m in ms:
            k = key_of(tool, m)
            current[k] = m.get("status")
            if m.get("status") == "survived":
                survivors.append((rank, tool, m, k))
            rank += 1
    say("")
    for r in results:
        if r.get("error"):
            say(f"**{r.get('tool')} did not finish:** {code(r['error'], 300)}")
            say("")
        for u in r.get("unmutated") or []:
            say(f"- {r.get('tool')} could not mutate `{u.get('file')}`: {code(u.get('error'), 200)}")
        if r.get("capped"):
            say(f"- {r.get('tool')}: {r['capped']} more changed line(s) past the cap were not mutated.")
    if any(r.get("unmutated") or r.get("capped") for r in results):
        say("")

    # Earlier runs' comments on this pull request: the feedback signal, and
    # what this run replaces.
    can_write = os.environ.get("CAN_WRITE", "true") == "true"
    repo, pr = os.environ["REPO"], os.environ["PR"]
    old = []
    try:
        comments = flat(gh(f"repos/{repo}/pulls/{pr}/comments?per_page=100", "--paginate", "--slurp"))
        for c in comments:
            meta = parse_meta(c.get("body"))
            if meta and (c.get("user") or {}).get("login") == BOT:
                old.append((c, meta))
    except Exception as e:  # noqa: BLE001
        warn(f"could not read the earlier review comments: {e}")

    if old:
        killed = [(c, m) for c, m in old if current.get(m.get("k")) in ("killed", "timeout")]
        alive = [(c, m) for c, m in old if current.get(m.get("k")) == "survived"]
        gone = [(c, m) for c, m in old if m.get("k") not in current]
        say(f"### Earlier survivors: {len(killed)} now killed, {len(alive)} still survive, "
            f"{len(gone)} not mutated this time")
        say("")
        say("| | Where | Change |")
        say("|:--|:------|:-------|")
        for group, label in ((killed, "killed"), (alive, "survives"), (gone, "not mutated")):
            for c, m in group:
                say(f"| {label} | `{m.get('file')}:{m.get('line')}` | "
                    f"{code(m.get('orig'), 50)} \u2192 {code(m.get('repl'), 50)} |")
        say("")

    survivors.sort(key=lambda s: (s[2].get("file", ""), s[2].get("line") or 0))
    max_comments = int(os.environ.get("MAX_COMMENTS") or 10)
    # A survivor already commented on the same line is left as it is; every
    # other earlier comment is deleted once the new review is up.
    keep = {}
    for c, m in old:
        if current.get(m.get("k")) == "survived" and c.get("line") is not None:
            keep[m["k"]] = c
    new = [s for s in survivors if s[3] not in keep]
    # GitHub refuses a whole review if one comment is off the diff (a line
    # the diff truncates, or a file too large for a patch).
    off = []
    if new and can_write:
        ok = diff_lines(repo, pr)
        if ok is not None:
            off = [s for s in new if (s[2].get("file"), s[2].get("line")) not in ok]
            new = [s for s in new if (s[2].get("file"), s[2].get("line")) in ok]
    posted = new[:max(0, max_comments - len(keep))]
    unposted = new[len(posted):] + off

    if survivors:
        say(f"### {len(survivors)} survivor(s)")
        say("")
        say("Each is a change to a line this pull request changed that no test noticed.")
        say("")
        for _, tool, m, k in survivors:
            say(f"- `{m.get('file')}:{m.get('line')}` ({tool} `{m.get('operator')}`): {describe(m)}")
        say("")
    else:
        say("No mutant of the changed lines survived.")
        say("")

    if not can_write:
        say("Not posted as review comments: a pull request from a fork gets a read-only "
            "token. The survivors are above.")
        return summary

    head = os.environ["HEAD_SHA"]
    if posted:
        body = ""
        if unposted:
            body = (f"{len(unposted)} more survivor(s) are listed in the run's summary: "
                    f"{os.environ.get('RUN_URL', '')}")
        review = {"commit_id": head, "event": "COMMENT", "body": body,
                  "comments": [{"path": m["file"], "line": int(m["line"]), "side": "RIGHT",
                                "body": comment_body(tool, m, k)}
                               for _, tool, m, k in posted]}
        try:
            gh(f"repos/{repo}/pulls/{pr}/reviews", "--method", "POST", data=review)
            say(f"Posted {len(posted)} review comment(s); {len(keep)} from an earlier run still apply"
                + (f"; {len(unposted)} more are only listed here." if unposted else "."))
        except Exception as e:  # noqa: BLE001
            warn(f"could not post the review: {e}")
            say(f"Could not post the review comments: {code(str(e), 300)}")
            return summary
    elif keep:
        say(f"No new review: the {len(keep)} comment(s) from an earlier run still apply.")

    stale = [c for c, m in old if m.get("k") not in keep or keep[m["k"]]["id"] != c["id"]]
    for c in stale:
        try:
            gh(f"repos/{repo}/pulls/comments/{c['id']}", "--method", "DELETE")
        except Exception as e:  # noqa: BLE001
            warn(f"could not delete an earlier comment ({c.get('id')}): {e}")
    if stale:
        say(f"Removed {len(stale)} comment(s) from earlier runs that no longer apply.")
    return summary


if __name__ == "__main__":
    try:
        lines = main()
    except Exception as e:  # noqa: BLE001
        warn(f"mutation review: {e}")
        lines = [f"Mutation review failed: {e}"]
    path = os.environ.get("GITHUB_STEP_SUMMARY")
    text = "\n".join(lines) + "\n"
    if path:
        with open(path, "a", encoding="utf-8") as f:
            f.write(text)
    # In the log too: the API serves a run's log but not its summary.
    sys.stdout.write(text)
    sys.exit(0)
