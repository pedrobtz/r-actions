#!/usr/bin/env bash
# ci-label.yml's step, case by case, against a fake gh that applies the
# workflow's own --jq to canned JSON. Wrong, a board shows a red package as
# green (a cancelled run counted as a pass, a pull request's run read as
# main's), or a card carries both labels, or every run rewrites them.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

python3 - "$root/.github/workflows/ci-label.yml" "$work/label.sh" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = next(s for s in wf["jobs"]["ci-label"]["steps"] if s.get("id") == "label")
open(sys.argv[2], "w").write(step["run"])
PY

cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
kind="$1 $2"; path="$2"; expr=""
while [ $# -gt 0 ]; do case "$1" in --jq) expr=$2; shift ;; esac; shift; done
fixture() {   # $1 name, $2 default (empty: the call fails, as a 404 does)
  f="$GH_FIXTURES/$1.json"
  if [ ! -f "$f" ]; then [ -n "$2" ] || exit 1; echo "$2" > "$f"; fi
  jq -r "$expr" "$f"
}
case "$kind" in
  "api "*)
    case "$path" in
      */labels/*) fixture "label-$(printf '%s' "${path##*/}" | sed 's/%3[Aa]/:/g' | tr -c 'a-z0-9' _)" "" ;;
      */workflows/*/runs*) id=${path#*/workflows/}; fixture "runs-${id%%/*}" '{"workflow_runs":[]}' ;;
      */actions/workflows*) fixture workflows '{"workflows":[]}' ;;
      *) fixture repo '{"default_branch":"main"}' ;;
    esac ;;
  "issue list") fixture issues '[]' ;;
esac
SH
chmod +x "$work/bin/gh"

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

fix() { mkdir -p "$work/$1"; printf '%s' "$3" > "$work/$1/$2.json"; }
run() {   # $1 case, $2 workflows input
  local d="$work/$1"; mkdir -p "$d"; : > "$d/gh.log"; : > "$d/out"
  env PATH="$work/bin:$PATH" GH_LOG="$d/gh.log" GH_FIXTURES="$d" GH_TOKEN=x REPO=o/pkg \
    WORKFLOWS="${2:-R-CMD-check}" BRANCH="" PASSING=main:passing FAILING=main:failing \
    GITHUB_OUTPUT="$d/out" bash "$work/label.sh" > "$d/log" 2>&1 || echo "exit $?" >> "$d/log"
}
writes() { grep -E '^(label create|issue edit)' "$work/$1/gh.log" | tr '\n' ';'; }
state() { sed -n 's/^state=//p' "$work/$1/out"; }

# Two workflows, both file extensions; three issues on the board's terms:
# two version issues and one stage issue that is not a version.
setup() {
  fix "$1" workflows '{"workflows":[{"id":11,"path":".github/workflows/R-CMD-check.yaml"},{"id":12,"path":".github/workflows/native-checks.yml"}]}'
  fix "$1" issues '[{"number":1,"title":"v0.1.3","labels":[{"name":"stage"},{"name":"main:passing"}]},{"number":2,"title":"v0.2.0","labels":[{"name":"stage"}]},{"number":3,"title":"Stage 1 — Framing","labels":[{"name":"stage"}]}]'
}
runs() {   # $1 case, $2 workflow id, then conclusion:event pairs, newest first
  local c=$1 id=$2 json="" sep=""; shift 2
  for r in "$@"; do json="${json}${sep}{\"conclusion\":\"${r%%:*}\",\"event\":\"${r##*:}\"}"; sep=,; done
  fix "$c" "runs-$id" "{\"workflow_runs\":[${json}]}"
}

setup red
runs red 11 failure:schedule success:push
runs red 12 success:push
run red "R-CMD-check.yaml, native-checks"
[ "$(state red)" = failing ] \
  && [ "$(writes red)" = "label create main:failing --repo o/pkg --color d73a4a --description Failing on main: R-CMD-check --force;issue edit 1 --repo o/pkg --add-label main:failing --remove-label main:passing;issue edit 2 --repo o/pkg --add-label main:failing;" ] \
  && ok "a failed scheduled run marks every version issue failing, named in the label, and drops passing" \
  || bad "red: [$(writes red)] $(cat "$work/red/log")"
grep -q 'issue edit 3' "$work/red/gh.log" && bad "a stage issue that is not a version was labelled" \
  || ok "a stage issue that is not a version is left alone"

setup green
runs green 11 success:schedule
runs green 12 success:push
fix green label-main_passing '{"description":"Every listed workflow passed on main"}'
run green "R-CMD-check native-checks"
[ "$(state green)" = passing ] && [ "$(writes green)" = "issue edit 2 --repo o/pkg --add-label main:passing;" ] \
  && ok "all passing: only the issue without the label is written, the label is current" \
  || bad "green: [$(writes green)] $(cat "$work/green/log")"

setup cancel
runs cancel 11 cancelled:schedule skipped:push failure:push success:push
run cancel
[ "$(state cancel)" = failing ] && ok "cancelled and skipped runs are passed over, not counted as passes" \
  || bad "cancel: $(state cancel) $(cat "$work/cancel/log")"

setup pr
runs pr 11 failure:pull_request success:schedule
fix pr label-main_passing '{"description":"Every listed workflow passed on main"}'
run pr
[ "$(state pr)" = passing ] && ok "a pull request's run does not speak for main" || bad "pr: $(state pr)"

setup none
runs none 11 cancelled:schedule
run none
[ "$(state none)" = unknown ] && [ -z "$(writes none)" ] \
  && ok "no conclusive run changes nothing" || bad "none: [$(writes none)] $(cat "$work/none/log")"

setup missing
runs missing 11 success:schedule
fix missing label-main_passing '{"description":"Every listed workflow passed on main"}'
run missing "R-CMD-check, vendor"
[ "$(state missing)" = passing ] && grep -q 'No workflow file named vendor' "$work/missing/log" \
  && ok "a listed workflow the repository lacks is warned about and left out" \
  || bad "missing: $(state missing) $(cat "$work/missing/log")"

setup done
runs done 11 failure:schedule
fix done issues '[{"number":1,"title":"v0.1.3","labels":[{"name":"stage"},{"name":"main:failing"}]}]'
fix done label-main_failing '{"description":"Failing on main: R-CMD-check"}'
run done
[ "$(state done)" = failing ] && [ -z "$(writes done)" ] \
  && ok "a run that changes nothing writes nothing" || bad "done: [$(writes done)] $(cat "$work/done/log")"

setup moved
runs moved 11 failure:schedule
runs moved 12 failure:schedule
fix moved issues '[{"number":1,"title":"v0.1.3","labels":[{"name":"stage"},{"name":"main:failing"}]}]'
fix moved label-main_failing '{"description":"Failing on main: R-CMD-check"}'
run moved "R-CMD-check native-checks"
[ "$(writes moved)" = "label create main:failing --repo o/pkg --color d73a4a --description Failing on main: R-CMD-check, native-checks --force;" ] \
  && ok "a new failure updates the description, not the issues" || bad "moved: [$(writes moved)]"

exit "$failed"
