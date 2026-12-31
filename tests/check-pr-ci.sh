#!/usr/bin/env bash
# Lean pull requests outside the `changes` gate: coverage.yml's jobs decide
# from the event in their `if:`, so the rule is written a second time there,
# and scripts/setup-pr-ci.sh turns it on. A wrong `if:` shows nowhere: the job
# is skipped, or runs, and both are green. tests/check-gate.sh has the gate.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
failed=0

# GitHub's operators and contains() are close enough to Python's for these
# expressions; a name that is not in the table below is an error, not false.
python3 - "$root/.github/workflows/coverage.yml" <<'PY' || failed=1
import re, sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]

def runs(job, event="pull_request", action="synchronize", labels=(), private=False, pr="", private_ci=""):
    names = {
        "github.event.pull_request.labels.*.name": list(labels),
        "github.event.repository.private": private,
        "github.event.action": action if event == "pull_request" else "",
        "github.event_name": event,
        "vars.R_ACTIONS_PRIVATE_CI": private_ci,
        "vars.R_ACTIONS_PR_CI": pr,
        "inputs.native": True,
    }
    expr = " ".join(jobs[job]["if"].split())
    for name in sorted(names, key=len, reverse=True):
        expr = expr.replace(name, repr(names[name]))
    expr = re.sub(r"!(?!=)", " not ", expr).replace("||", " or ").replace("&&", " and ")
    return bool(eval(expr, {"__builtins__": {}}, {
        "contains": lambda seq, x: x in seq, "startsWith": lambda s, x: s.startswith(x)}))

full = ["full-ci"]
cases = [
    ("a pull request without the variable", True, {}),
    ("lean, push", False, dict(pr="lean")),
    ("lean, opened", False, dict(pr="lean", action="opened")),
    ("lean, full-ci added", True, dict(pr="lean", action="labeled", labels=full)),
    ("lean, push under full-ci", False, dict(pr="lean", labels=full)),
    ("lean, schedule", True, dict(pr="lean", event="schedule")),
    ("lean, push to main", True, dict(pr="lean", event="push")),
    ("lean, dispatch", True, dict(pr="lean", event="workflow_dispatch")),
    ("private, push", False, dict(private=True)),
    ("private, full-ci", True, dict(private=True, labels=full)),
    ("private, schedule", False, dict(private=True, event="schedule")),
    ("private set to full", True, dict(private=True, private_ci="full")),
    ("private set to full, lean, push", False, dict(private=True, private_ci="full", pr="lean")),
]
bad = 0
for job in ("coverage", "native"):
    for name, want, kw in cases:
        got = runs(job, **kw)
        print(f"{'ok  ' if got == want else 'FAIL'} coverage.yml {job}: {name}: {'runs' if got else 'skipped'}")
        bad |= got != want
sys.exit(bad)
PY

# The setup script against a scripted gh that records what would be changed.
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
case "$1 $2" in
  "variable get") [ -n "${VALUE:-}" ] && echo "$VALUE" || exit 1 ;;
  "label list") printf '%s\n' ${HAVE:-} ;;
  *) echo "$*" >> "$CALLS" ;;
esac
STUB
chmod +x "$work/bin/gh"
# setup NAME WANT ARGS...: the calls that change something, `;`-joined.
setup() {
  local name=$1 want=$2 got; shift 2
  : > "$work/calls"
  PATH="$work/bin:$PATH" CALLS="$work/calls" bash "$root/scripts/setup-pr-ci.sh" "$@" > "$work/out" 2>&1 || true
  got=$(cut -d' ' -f1-3 "$work/calls" | paste -sd ';' -)
  if [ "$got" = "$want" ]; then echo "ok   setup: $name"
  else echo "FAIL setup: $name: got [$got], want [$want]"; failed=1; fi
}
SET="variable set R_ACTIONS_PR_CI" LABEL="label create full-ci"
setup "a dry run changes nothing"        ""             o/r
setup "--apply sets both"                "$SET;$LABEL"  o/r --apply
HAVE=full-ci setup "an existing label is left alone" "$SET" o/r --apply
VALUE=lean HAVE=full-ci setup "a second run changes nothing" "" o/r --apply
setup "several repositories"             "$SET;$LABEL;$SET;$LABEL" o/r o/s --apply
VALUE=lean setup "--off deletes the variable" "variable delete R_ACTIONS_PR_CI" o/r --off --apply
setup "--off with nothing set"           ""             o/r --off --apply
setup "an unknown option changes nothing" ""            o/r --aply --apply
setup "a bare name changes nothing"      ""             r --apply

exit "$failed"
