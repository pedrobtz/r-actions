#!/usr/bin/env bash
# The tier gate and the checks scripts/setup-tier-gate.sh requires.
#
# The gate is the one check a ruleset requires, so a wrong answer either
# blocks every merge or lets a red run through, and neither shows anywhere
# else. The setup script's list of required checks matters the same way: a
# required check that never reports (a calling job with an `if:`, a caller
# with a `paths` filter) blocks every pull request.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/r-cmd-check.yml" "$work/gate.sh" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
step = next(s for s in doc["jobs"]["tier-gate"]["steps"] if s.get("id") == "tier-gate")
open(sys.argv[2], "w").write(step["run"])
PY

failed=0
# gate NAME WANT NEEDS: the step's exit status for that `needs` context.
gate() {
  local rc=0
  NEEDS=$3 bash "$work/gate.sh" >/dev/null 2>&1 || rc=$?
  if [ "$rc" = "$2" ]; then echo "ok   gate: $1"
  else echo "FAIL gate: $1: exit $rc, want $2"; failed=1; fi
}
r() { printf '"%s": {"result": "%s", "outputs": {}}' "$1" "$2"; }
gate "every job passed"         0 "{$(r changes success), $(r runners success)}"
gate "skipped counts as passed" 0 "{$(r changes success), $(r runners success), $(r nold skipped)}"
gate "a failure fails"          1 "{$(r changes success), $(r runners failure), $(r nold skipped)}"
gate "a cancellation fails"     1 "{$(r changes success), $(r runners cancelled)}"
gate "a failed gate job fails"  1 "{$(r changes failure), $(r runners success)}"

# contexts CASE WANT: the candidate checks for the workflows in $work/CASE,
# context and r-actions workflow per line, sorted, `;`-joined.
contexts() {
  local got
  got=$(bash "$root/scripts/setup-tier-gate.sh" --contexts "$work/$1" main 2>/dev/null |
          cut -f1,3 | tr '\t' '=' | sort | paste -sd ';' -)
  if [ "$got" = "$2" ]; then echo "ok   contexts: $1"
  else echo "FAIL contexts: $1: got [$got], want [$2]"; failed=1; fi
}
wf() { mkdir -p "$work/$1"; cat > "$work/$1/$2"; }

wf pkg R-CMD-check.yaml <<'Y'
on: {pull_request: null, schedule: [{cron: '0 0 * * 0'}]}
jobs:
  R-CMD-check:
    uses: pedrobtz/r-actions/.github/workflows/r-cmd-check.yml@v1
  configure-scripts:
    runs-on: ubuntu-latest
    steps: [{run: true}]
Y
wf pkg native-checks.yml <<'Y'
on: [pull_request, workflow_dispatch]
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
  lto:
    name: link-time
    uses: pedrobtz/r-actions/.github/workflows/lto.yml@v1
  rchk:
    if: github.event_name != 'pull_request'
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
  named:
    name: ${{ github.event_name }}
    uses: pedrobtz/r-actions/.github/workflows/valgrind.yml@v1
Y
wf pkg fuzz.yml <<'Y'
on:
  pull_request:
    paths: ['src/**']
jobs:
  fuzz:
    uses: pedrobtz/r-actions/.github/workflows/fuzz.yml@v1
Y
wf pkg other-base.yml <<'Y'
on:
  pull_request:
    branches: [release]
jobs:
  platforms:
    uses: pedrobtz/r-actions/.github/workflows/platforms.yml@v1
Y
wf pkg weekly.yml <<'Y'
on:
  schedule: [{cron: '0 0 * * 0'}]
jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
Y
wf pkg elsewhere.yml <<'Y'
on: pull_request
jobs:
  lint:
    uses: someone/else/.github/workflows/lint.yml@v1
Y
contexts pkg "R-CMD-check / tier gate=r-cmd-check.yml;link-time / tier gate=lto.yml;sanitizers / tier gate=sanitizers.yml"

wf dup a.yml <<'Y'
on: pull_request
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
Y
wf dup b.yaml <<'Y'
on: pull_request
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@tier-gate
Y
contexts dup "sanitizers / tier gate=sanitizers.yml"

exit "$failed"
