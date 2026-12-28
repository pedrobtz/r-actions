#!/usr/bin/env python3
"""Assemble mutation.yml (PR mode), r-mutation.yml and mutation-review.yml
from the scripts in this directory. Run from the r-actions checkout root.

mutation.yml's original steps are read from git (origin/main), so this is
repeatable."""
import pathlib
import re
import subprocess
import sys

here = pathlib.Path(__file__).resolve().parent
wf = pathlib.Path(".github/workflows")


def indent(text, n):
    pad = " " * n
    return "\n".join((pad + l) if l.strip() else "" for l in text.rstrip("\n").split("\n"))


def block_after(text, marker):
    """The `run: |` body of the step whose name line contains marker."""
    i = text.index(marker)
    j = text.index("        run: |\n", i) + len("        run: |\n")
    out = []
    for line in text[j:].split("\n"):
        if line.strip() and not line.startswith("          "):
            break
        out.append(line[10:] if line.strip() else "")
    while out and not out[-1]:
        out.pop()
    return "\n".join(out) + "\n"


orig = subprocess.run(["git", "show", "origin/main:.github/workflows/mutation.yml"],
                      capture_output=True, text=True, check=True).stdout
cur = (wf / "mutation.yml").read_text()

install = block_after(orig, "- name: Install clang and Mull")
configure = block_after(orig, "- name: Configure and build")
run = block_after(orig, "- name: Run the mutants")
report = block_after(orig, "- name: Report the survivors")

configure = configure.replace(
    '''  echo "timeout: ${TIMEOUT}"
  if [ -n "${MUTATORS:-}" ]; then''',
    '''  echo "timeout: ${TIMEOUT}"
  # A changed-lines run, on a few lines, can afford more than Mull's
  # default set.
  if [ -n "${DIFF_REF:-}" ] && [ -z "${MUTATORS:-}" ]; then
    MUTATORS=$'cxx_default\\ncxx_logical\\ncxx_calls\\nnegate_mutator'
  fi
  if [ -n "${MUTATORS:-}" ]; then''')
configure = configure.replace(
    '''} > "$cfg"''',
    '''  if [ -n "${DIFF_REF:-}" ]; then
    echo "gitDiffRef: ${DIFF_REF}"
    echo "gitProjectRoot: ${GITHUB_WORKSPACE}"
  fi
} > "$cfg"''')
configure = configure.replace(
    '''cfg="$RUNNER_TEMP/mull.yml"''',
    '''cfg="$RUNNER_TEMP/mull.yml"
# The summary's seconds count the instrumented build and the run, as
# r-mutation's count mutator's compile, baseline and mutants.
date +%s > "$RUNNER_TEMP/mull.start"''', 1)
assert "gitDiffRef" in configure and "negate_mutator" in configure and "mull.start" in configure, \
    "configure patch failed"

run = run.replace(''': > "$RUNNER_TEMP/mull.log"''',
                  ''': > "$RUNNER_TEMP/mull.log"
start=$(cat "$RUNNER_TEMP/mull.start" 2>/dev/null || date +%s)''')
run = run.replace('''cp "$RUNNER_TEMP/mull.log" mull.log''',
                  '''cp "$RUNNER_TEMP/mull.log" mull.log
echo $(( $(date +%s) - start )) > "$RUNNER_TEMP/mull.seconds"''')
assert "mull.seconds" in run, "run patch failed"

job = (here / "mutation-job.yml").read_text()
for key, body, n in (("INSTALL", install, 10), ("CONFIGURE", configure, 10),
                     ("RUN", run, 10), ("REPORT", report, 10),
                     ("CHOOSE", (here / "mull-select.py").read_text(), 10)):
    job = job.replace(f"@@{key}@@", indent(body, n))
assert "@@" not in job

head = cur[:cur.index("  mutation:\n    needs: changes")]
(wf / "mutation.yml").write_text(head + job.rstrip("\n") + "\n")

changes = cur[cur.index("  changes:\n    name: docs-only gate"):cur.index("  mutation:\n    needs: changes")]

r_head = (here / "r-mutation.head.yml").read_text()
r_tail = (here / "r-mutation.tail.yml").read_text()
driver = (here / "r-mutation.R").read_text()
r_tail = r_tail.replace("@@DRIVER@@", indent(driver, 10))
(wf / "r-mutation.yml").write_text(r_head + changes + r_tail.rstrip("\n") + "\n")

rv = (here / "mutation-review.head.yml").read_text()
rv = rv.replace("@@REVIEW@@", indent((here / "review.py").read_text(), 10))
(wf / "mutation-review.yml").write_text(rv.rstrip("\n") + "\n")
print("wrote mutation.yml, r-mutation.yml, mutation-review.yml")
