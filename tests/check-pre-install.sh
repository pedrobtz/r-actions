#!/usr/bin/env bash
# `pre-install` puts a binary in the library before the dependency install,
# so that pak counts it and does not build it from source. That holds only if
# the command runs where the install will look: after the step that points
# R_LIBS at the job's library (`deps-lib`), after the cache restore that
# fills it (`deps-cache`), so the restore cannot overwrite what it put there,
# after setup-r (which sets R_LIBS_USER on the runners), and before the
# install itself. v1.59.0 ran it before `deps-lib` in the two cached
# container jobs, and duckdb built from source for 39.5 minutes on clang23
# (zutable, 2026-12-30, #182).
#
# Checked on every job of every workflow that takes `pre-install`, not just
# the two that broke: each job that installs dependencies, bar `nosuggests`
# (which checks without the Suggests on purpose), must run the command, in
# that order.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

python3 - "$root/.github/workflows" <<'PY'
import glob, os, sys, yaml

SKIP = {("r-cmd-check.yml", "nosuggests")}
failed = 0
checked = 0

def bad(msg):
    global failed
    failed += 1
    print("FAIL " + msg)

for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml"))):
    name = os.path.basename(path)
    w = yaml.safe_load(open(path))
    on = w.get(True, w.get("on")) or {}
    inputs = ((on.get("workflow_call") or {}).get("inputs")) or {}
    if "pre-install" not in inputs:
        continue
    for job, d in w["jobs"].items():
        steps = d.get("steps") or []
        def where(pred):
            return [i for i, s in enumerate(steps) if pred(s)]
        installs = where(lambda s: s.get("name") == "Install dependencies"
                         or "r-lib/actions/setup-r-dependencies@" in s.get("uses", ""))
        if not installs or (name, job) in SKIP:
            continue
        checked += 1
        where_ = f"{name} {job}"
        pre = where(lambda s: s.get("id") == "pre-install")
        if len(pre) != 1:
            bad(f"{where_}: {len(pre)} pre-install steps, want 1")
            continue
        p = pre[0]
        was = failed
        if steps[p].get("if") != "inputs.pre-install != ''":
            bad(f"{where_}: pre-install's if is {steps[p].get('if')!r}")
        if steps[p].get("env", {}).get("PRE_INSTALL") != "${{ inputs.pre-install }}":
            bad(f"{where_}: pre-install does not take the command through env")
        if p > installs[0]:
            bad(f"{where_}: pre-install (step {p}) runs after the install (step {installs[0]})")
        # Anything before the install that sets up the library it uses
        # comes before pre-install too.
        before = [i for i in where(lambda s: s.get("id") in ("deps-lib", "deps-cache")
                                   or "r-lib/actions/setup-r@" in s.get("uses", "")
                                   or "R_LIBS" in s.get("run", ""))
                  if i < installs[0]]
        for b in before:
            if b > p:
                what = steps[b].get("id") or steps[b].get("name") or steps[b].get("uses")
                bad(f"{where_}: pre-install (step {p}) runs before {what} (step {b}), "
                    "which sets up the library the install uses")
        if failed == was:
            print(f"ok   {where_}: pre-install at step {p}, after {before}, before install {installs[0]}")

if checked < 5:
    bad(f"only {checked} jobs checked; expected the runners, containers and nold "
        "jobs of r-cmd-check.yml and the UBSan and ASan jobs of sanitizers.yml at least")
sys.exit(1 if failed else 0)
PY
