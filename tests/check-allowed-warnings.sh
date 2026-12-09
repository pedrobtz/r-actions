#!/usr/bin/env bash
# `allowed-warnings`: r-cmd-check.yml had it, and sanitizers.yml (UBSan),
# valgrind.yml, lto.yml and cran-special.yml (rcnst) run the same
# `rcmdcheck(error_on = "warning")` without it, so zufuzz.libfuzzer, which
# vendors libFuzzer unpatched, was green in R-CMD-check and red in all four
# on two warnings r-cmd-check excused (#158).
#
# Two halves. The wiring, for every job that runs the check: an empty list
# keeps error_on = "warning", a list drops it to "error", and then the gate
# step follows the check, reads the list through `env:`, and reads the log
# where the check writes it. And the gate itself, one script copied into
# every job, run on check logs written the ways R CMD check writes them.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work" <<'PY'
import pathlib, sys, yaml

wf_dir, work = pathlib.Path(sys.argv[1]), sys.argv[2]
EXPR = """${{ inputs.allowed-warnings == '' && '"warning"' || '"error"' }}"""
GATE = "Fail on any unexpected check warning"
# Each workflow and the jobs in it that run R CMD check with error_on.
EXPECTED = {
    "r-cmd-check.yml": {"runners", "containers", "nosuggests", "nold"},
    "sanitizers.yml": {"sanitizers"},
    "valgrind.yml": {"valgrind"},
    "lto.yml": {"lto"},
    "cran-special.yml": {"rcnst"},
}
errors, scripts = [], {}

for name, want in EXPECTED.items():
    text = (wf_dir / name).read_text()
    wf = yaml.safe_load(text)
    spec = wf[True]["workflow_call"]["inputs"].get("allowed-warnings")
    if not spec or spec.get("type") != "string" or spec.get("default") != "":
        errors.append(f"{name}: no `allowed-warnings` string input defaulting to empty")
    for line in text.splitlines():
        if ("error_on" in line or "error-on:" in line) and '"warning"' in line \
                and EXPR not in line and not line.lstrip().startswith("#") \
                and "`" not in line:
            errors.append(f"{name}: error_on fixed at warning: {line.strip()}")
    seen = set()
    for job_id, job in wf["jobs"].items():
        steps = job.get("steps", [])
        checks = [i for i, s in enumerate(steps)
                  if EXPR in str(s.get("run", "")) or EXPR in str((s.get("with") or {}).get("error-on", ""))]
        if not checks:
            continue
        seen.add(job_id)
        where = f"{name} {job_id}"
        if len(checks) != 1:
            errors.append(f"{where}: {len(checks)} checks with error_on, expected 1")
            continue
        check = steps[checks[0]]
        # check-r-package writes to check/ itself; an rcmdcheck call must say so.
        if "run" in check and 'check_dir = "check"' not in check["run"]:
            errors.append(f"{where}: rcmdcheck has no check_dir = \"check\", so the log is in a temporary directory")
        gates = [i for i, s in enumerate(steps) if s.get("name") == GATE]
        if len(gates) != 1 or gates[0] != checks[0] + 1:
            errors.append(f"{where}: the gate step does not directly follow the check")
            continue
        gate = steps[gates[0]]
        if "inputs.allowed-warnings != ''" not in str(gate.get("if", "")):
            errors.append(f"{where}: the gate does not run only when a list is given")
        if (gate.get("env") or {}).get("ALLOWED") != "${{ inputs.allowed-warnings }}":
            errors.append(f"{where}: the list does not reach the gate through env")
        if "${{" in gate["run"]:
            errors.append(f"{where}: the gate's script interpolates an expression")
        scripts.setdefault(gate["run"], []).append(where)
    if seen != want:
        errors.append(f"{name}: checks with error_on in {sorted(seen)}, expected {sorted(want)}")

if len(scripts) != 1:
    errors.append("the gate's script differs between jobs: "
                  + "; ".join(", ".join(w) for w in scripts.values()))
for e in errors:
    print(f"FAIL {e}")
if errors:
    sys.exit(1)
print(f"ok   wiring: {sum(len(w) for w in scripts.values())} jobs in {len(EXPECTED)} workflows, one gate script")
open(f"{work}/gate.sh", "w").write(next(iter(scripts)))
PY

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

# run_gate <case> <allowed> [log]: runs the gate in its own directory, with
# the log at check/pkg.Rcheck/00check.log when one is given; sets rc.
run_gate() {
  local d="$work/$1"
  mkdir -p "$d"
  if [ $# -ge 3 ]; then
    mkdir -p "$d/check/pkg.Rcheck"
    printf '%s\n' "$3" > "$d/check/pkg.Rcheck/00check.log"
  fi
  set +e
  ( cd "$d" && ALLOWED="$2" bash "$work/gate.sh" > "$d/out" 2>&1 )
  rc=$?
  set -e
}
expect() {   # <case> <want rc: 0 or 1> [text the output must contain]
  local got=pass; [ "$rc" -eq 0 ] || got=fail
  local want=pass; [ "$2" -eq 0 ] || want=fail
  if [ "$got" != "$want" ]; then
    bad "$1: the gate should $want, it did $got"; sed 's/^/     /' "$work/$1/out"; return
  fi
  if [ $# -ge 3 ] && ! grep -qF -- "$3" "$work/$1/out"; then
    bad "$1: output does not say '$3'"; sed 's/^/     /' "$work/$1/out"; return
  fi
  ok "$1"
}

# What zufuzz.libfuzzer's check reported in all four jobs (#158).
libfuzzer='* checking whether package can be installed ... OK
* checking compilation flags used ... WARNING
Compilation used the following non-portable flag(s):
  -Wno-unused-parameter
* checking compiled code ... WARNING
File zufuzz.libfuzzer/libs/zufuzz.libfuzzer.so:
  Found _Exit, possibly from _Exit (C)
  Found exit, possibly from exit (C)
  Found stderr, possibly from stderr (C)
* checking examples ... OK
* DONE
Status: 2 WARNINGs'

run_gate libfuzzer-both-allowed $'compiled code\ncompilation flags used' "$libfuzzer"
expect libfuzzer-both-allowed 0 "No warnings outside the allow-list."

run_gate libfuzzer-one-allowed 'compiled code' "$libfuzzer"
expect libfuzzer-one-allowed 1 "compilation flags used"

# Blank lines, comments and surrounding space are ignored.
run_gate list-with-comments $'\n  # libFuzzer, vendored unpatched\n  compiled code  \n\ncompilation flags used\n' "$libfuzzer"
expect list-with-comments 0

# Anchored at both ends: a prefix is not a match, a regular expression is.
run_gate anchored-prefix $'compiled\ncompilation flags used' "$libfuzzer"
expect anchored-prefix 1 "compiled code"
run_gate anchored-regex 'compil.*' "$libfuzzer"
expect anchored-regex 0

# --as-cran timings put the status after "[15s/16s]".
run_gate timed $'compiled code\ncompilation flags used' \
  "$libfuzzer"$'\n* checking whether package can be installed ... [15s/16s] WARNING\nFound the following significant warnings:'
expect timed 1 "whether package can be installed"

# A step with output of its own prints the status on a line by itself.
run_gate own-line 'compiled code' $'* checking tests ...\n  Running \'testthat.R\'\n WARNING\nRunning the tests gave warnings\n* DONE'
expect own-line 1 "tests"

run_gate clean 'compiled code' $'* checking compiled code ... OK\n* DONE\nStatus: OK'
expect clean 0 "No warnings outside the allow-list."

# No log: the check stopped before it could report, and that is a failure.
run_gate no-log 'compiled code'
expect no-log 1 "No check/*.Rcheck/00check.log to read"

exit "$failed"
