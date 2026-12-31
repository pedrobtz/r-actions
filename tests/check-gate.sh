#!/usr/bin/env bash
# The `changes` gate's decisions, case by case: labels, profile and file
# rules. The gate is a shell script inside YAML, carried identically by every
# gated workflow, and a wrong answer either drops a check (a skip that should
# not happen) or wastes one -- neither of which fails anything visibly. This
# runs the copy in changes.yml with `gh` stubbed to list the given files.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

python3 - "$root/.github/workflows/changes.yml" "$work/gate.sh" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
open(sys.argv[2], "w").write(doc["jobs"]["changes"]["steps"][0]["run"])
PY

cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
# `gh api .../compare/...` with --jq: the count, then one path per line.
# `gh api .../actions/workflows/<file>/runs...`: the last successful
# scheduled run's head commit, from $LAST; `deny` fails as a token without
# `actions: read` does.
# `gh api repos/o/r`: whether the repository is private, from $API_PRIVATE.
set -f
case "$2" in
  # The settle lookup: this caller's completed pull-request runs, newest
  # first, from $RUNS (a JSON array); `deny` fails.
  *event=pull_request*)
    [ "${RUNS:-}" = deny ] && exit 1
    printf '{"workflow_runs":%s}\n' "${RUNS:-[]}"; exit 0 ;;
  # The push's own changes (before...after) under full-ci, from $PUSHED;
  # `deny` fails. Unset, a push event's compare below answers.
  */compare/c...d)
    if [ -n "${PUSHED:-}" ]; then
      [ "$PUSHED" = deny ] && exit 1
      printf '%s\n' $PUSHED; exit 0
    fi ;;
  */actions/workflows/*)
    [ "${LAST:-}" = deny ] && exit 1
    printf '%s\n' "${LAST:-}"; exit 0 ;;
  repos/o/r)
    [ "${API_PRIVATE:-}" = deny ] && exit 1
    printf '%s\n' "${API_PRIVATE:-false}"; exit 0 ;;
esac
printf '%s\n' "$(wc -w <<<"$FILES" | tr -d ' ')" $FILES
STUB
# The anonymous fallback: $ANON is the last run's head commit, empty for none.
cat > "$work/bin/curl" <<'STUB'
#!/usr/bin/env bash
case "$*" in
  *event=pull_request*)
    [ "${ANON_RUNS:-fail}" = fail ] && exit 22
    printf '{"workflow_runs":%s}\n' "$ANON_RUNS"; exit 0 ;;
esac
[ "${ANON:-}" = fail ] && exit 22
printf '{"workflow_runs":[{"head_sha":"%s"}]}\n' "${ANON:-}"
STUB
# The day of the month, from $DAY.
cat > "$work/bin/date" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "${DAY:-15}"
STUB
chmod +x "$work/bin/gh" "$work/bin/curl" "$work/bin/date"

failed=0
# case <name> <expected outputs> <event> <labels JSON> <workflow> <profile>
#      <files> [workflow_ref] [file rules] [skip-r-only]
case_() {
  local name=$1 want=$2 out
  out=$(mktemp -p "$work")
  env PATH="$work/bin:$PATH" GITHUB_OUTPUT="$out" GITHUB_STEP_SUMMARY=/dev/null \
    REPO=o/r EVENT="$3" LABELS="$4" R_ACTIONS_WORKFLOW="$5" R_ACTIONS_PROFILE="$6" \
    FILES="$7" WORKFLOW_REF="${8:-o/r/.github/workflows/native-checks.yaml@refs/pull/1/merge}" \
    FILE_RULES="${9:-true}" R_ACTIONS_SKIP_R_ONLY="${10:-}" \
    PR_BASE=a PR_HEAD=b BEFORE=c AFTER=d FORCED=false HEAD_SHA=abc123 BRANCH=main \
    PRIVATE="${PRIVATE-false}" PRIVATE_CI="${PRIVATE_CI:-}" PR_CI="${PR_CI:-}" \
    ACTION="${ACTION:-}" HEAD_REF=topic HEAD_REPO=o/r RUN_ID=99 \
    R_ACTIONS_QUICK_RUNNERS="${QR:-}" R_ACTIONS_QUICK_CONTAINERS="${QC:-}" \
    bash "$work/gate.sh" >/dev/null 2>&1
  # The settle cases name their own outputs in $KEYS; the rest compare the
  # first three.
  local got; got=$(grep -E "^(${KEYS:-docs-only|scope|profile})=" "$out" | tr '\n' ' ' | sed 's/ $//')
  if [ "$got" = "$want" ]; then echo "ok   $name"
  else echo "FAIL $name: got [$got], want [$want]"; failed=1; fi
}

R=R/x.R C=src/a.c
case_ "pull request, auto: quick"           "docs-only=false scope=code profile=quick" pull_request '[]' fuzz auto "$R"
case_ "pull request, auto, full-ci: full"   "docs-only=false scope=code profile=full"  pull_request '["full-ci"]' fuzz auto "$R"
case_ "push, auto: quick"                   "docs-only=false scope=code profile=quick" push null fuzz auto "$R"
case_ "dispatch, auto: full"                "docs-only=false scope=code profile=full"  workflow_dispatch null fuzz auto "$R"
case_ "schedule, auto: full"                "docs-only=false scope=code profile=full"  schedule null fuzz auto "$R"
case_ "release, auto: quick"                "docs-only=false scope=code profile=quick" release null fuzz auto "$R"
case_ "push, explicit quick stays quick"    "docs-only=false scope=code profile=quick" push null fuzz quick "$R"
case_ "no profile input: full"              "docs-only=false scope=code profile=full"  pull_request '[]' fuzz "" "$R"
case_ "skip-ci:fuzz skips fuzz"             "docs-only=true scope=docs profile=full"   pull_request '["skip-ci:fuzz"]' fuzz "" "$C"
case_ "skip-ci:fuzz leaves lto alone"       "docs-only=false scope=code profile=full"  pull_request '["skip-ci:fuzz"]' lto "" "$C"
case_ "ci:minimal: one quick check"         "docs-only=true scope=metadata profile=quick" pull_request '["ci:minimal"]' r-cmd-check auto "$C"
case_ "ci:docs: nothing runs"               "docs-only=true scope=docs profile=quick"  pull_request '["ci:docs"]' r-cmd-check auto "$C"
case_ "ci:docs outranks ci:minimal"         "docs-only=true scope=docs profile=quick"  pull_request '["ci:minimal","ci:docs"]' r-cmd-check auto "$C"
case_ "full-ci overrides ci:docs"           "docs-only=false scope=code profile=full"  pull_request '["ci:docs","full-ci"]' r-cmd-check auto "$C"
case_ "full-ci overrides skip labels"       "docs-only=false scope=code profile=full"  pull_request '["skip-ci:fuzz","ci:minimal","full-ci"]' fuzz auto "$C"
case_ "labels are ignored on push"          "docs-only=false scope=code profile=full"  push '["skip-ci:fuzz"]' fuzz "" "$C"
case_ "a label must match exactly"          "docs-only=false scope=code profile=full"  pull_request '["skip-ci:fuzz-hour","good first issue"]' fuzz "" "$C"
case_ "housekeeping files are docs"         "docs-only=true scope=docs profile=full"   pull_request '[]' fuzz "" "CRAN-SUBMISSION .gitignore .github/workflows/cran-release.yaml"
case_ "the caller's own workflow is code"   "docs-only=false scope=code profile=full"  pull_request '[]' fuzz "" "CRAN-SUBMISSION .github/workflows/native-checks.yaml"
case_ "unreadable workflow_ref: wf is code" "docs-only=false scope=code profile=full"  pull_request '[]' fuzz "" ".github/workflows/x.yaml" "weird"
case_ ".Rbuildignore is code"               "docs-only=false scope=code profile=full"  pull_request '[]' fuzz "" ".Rbuildignore"
case_ "DESCRIPTION + CRAN-SUBMISSION: meta" "docs-only=true scope=metadata profile=full" pull_request '[]' fuzz "" "DESCRIPTION CRAN-SUBMISSION"
case_ "file rules off: docs change runs"    "docs-only=false scope=code profile=full"  pull_request '[]' fuzz "" "README.md" "" false
case_ "file rules off: a label still skips" "docs-only=true scope=docs profile=full"   pull_request '["skip-ci:fuzz"]' fuzz "" "$C" "" false

# An R-only change: nothing outside R/, man/, vignettes/ and tests/testthat,
# beside documentation and metadata. Only a workflow that says it reads no R
# (skip-r-only) skips it; everything else still sees `code`.
RO="R/x.R tests/testthat/test-x.R tests/testthat.R man/x.Rd vignettes/x.Rmd"
case_ "r-only, opted in: skipped"           "docs-only=true scope=r-only profile=full"  pull_request '[]' fuzz "" "$RO" "" true true
case_ "r-only, not opted in: code"          "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$RO"
case_ "r-only, opted in as false: code"     "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$RO" "" true false
case_ "r-only with docs and metadata"       "docs-only=true scope=r-only profile=quick" pull_request '[]' fuzz auto "$R NEWS.md DESCRIPTION" "" true true
case_ "r-only on a push"                    "docs-only=true scope=r-only profile=full"  push null fuzz "" "$R" "" true true
case_ "R and C together: code"              "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$R $C" "" true true
case_ "tests/ outside testthat is code"     "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$R tests/ctest.c" "" true true
case_ "inst/, tools/, fuzz/ are code"       "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$R inst/x tools/y fuzz/z" "" true true
case_ "configure and Makevars are code"     "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$R configure" "" true true
case_ "full-ci: an r-only change runs"      "docs-only=false scope=code profile=full"   pull_request '["full-ci"]' fuzz auto "$R" "" true true
case_ "docs only stays docs when opted in"  "docs-only=true scope=docs profile=full"    pull_request '[]' fuzz "" "README.md" "" true true
case_ "metadata stays metadata when opted in" "docs-only=true scope=metadata profile=full" pull_request '[]' fuzz "" "DESCRIPTION" "" true true
case_ "file rules off: r-only runs"         "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "$R" "" false true
case_ "a rename out of R/ is code"          "docs-only=false scope=code profile=full"   pull_request '[]' fuzz "" "R/x.R src/x.c" "" true true

# A scheduled run on the commit its workflow's last successful scheduled run
# checked is skipped -- except in the first seven days of a month, and
# whenever the answer is unclear. The commit here is abc123.
U="docs-only=true scope=unchanged profile=full"
# The workflow in these is rchk; fuzz is exempt and has its own case.
F="docs-only=false scope=code profile=full"
LAST=abc123 case_ "schedule, unchanged: skipped"        "$U" schedule null rchk auto "$R"
LAST=0ld5ha case_ "schedule, moved: runs"               "$F" schedule null rchk auto "$R"
LAST= case_ "schedule, no earlier run: runs"      "$F" schedule null rchk auto "$R"
LAST=abc123 DAY=03 case_ "schedule, first week: runs"          "$F" schedule null rchk auto "$R"
LAST=abc123 DAY=07 case_ "schedule, day 7 runs, day 8 skips"   "$F" schedule null rchk auto "$R"
LAST=abc123 DAY=08 case_ "schedule, day 8: skipped"            "$U" schedule null rchk auto "$R"
LAST=deny ANON=abc123 case_ "schedule, token denied, anon: skips" "$U" schedule null rchk auto "$R"
LAST=deny ANON=fail case_ "schedule, both lookups fail: runs"   "$F" schedule null rchk auto "$R"
LAST=abc123 case_ "schedule, odd workflow_ref: runs"    "$F" schedule null rchk auto "$R" "weird"
LAST=abc123 case_ "dispatch on that commit: runs"       "$F" workflow_dispatch null fuzz auto "$R"
LAST=abc123 case_ "schedule, fuzz, unchanged: runs"   "$F" schedule null fuzz auto "$R"
LAST=abc123 case_ "push on that commit: classified"     "docs-only=false scope=code profile=quick" push null fuzz auto "$R"

# A private repository pays for its minutes: one quick R CMD check, unless a
# manual run, `full-ci` or the R_ACTIONS_PRIVATE_CI variable asks for more.
Q="docs-only=true scope=metadata profile=quick"
PRIVATE=true case_ "private, pull request: one quick check"  "$Q" pull_request '[]' r-cmd-check auto "$C"
PRIVATE=true case_ "private, no profile input: the same"     "$Q" pull_request '[]' valgrind "" "$C"
PRIVATE=true case_ "private, push: the same"                 "$Q" push null r-cmd-check auto "$C"
PRIVATE=true case_ "private, schedule: the same"             "$Q" schedule null rchk auto "$C"
PRIVATE=true case_ "private, file rules off: the same"       "$Q" pull_request '[]' fuzz "" "$C" "" false
PRIVATE=true case_ "private, docs change: still nothing"     "docs-only=true scope=docs profile=quick" pull_request '[]' r-cmd-check auto "README.md"
PRIVATE=true case_ "private, ci:docs: still nothing"         "docs-only=true scope=docs profile=quick" pull_request '["ci:docs"]' r-cmd-check auto "$C"
PRIVATE=true case_ "private, full-ci: full"                  "docs-only=false scope=code profile=full" pull_request '["full-ci"]' fuzz auto "$C"
PRIVATE=true case_ "private, dispatch: full"                 "docs-only=false scope=code profile=full" workflow_dispatch null fuzz auto "$C"
PRIVATE=true PRIVATE_CI=full case_ "private, variable full: as public" "docs-only=false scope=code profile=quick" pull_request '[]' fuzz auto "$C"
PRIVATE= API_PRIVATE=true case_ "event silent, API private: quick"  "$Q" schedule null rchk auto "$C"
PRIVATE= API_PRIVATE=false case_ "event silent, API public: runs"   "$F" schedule null rchk auto "$C"
PRIVATE= API_PRIVATE=deny case_ "event silent, API fails: runs"     "$F" schedule null rchk auto "$C"

# Lean pull requests (R_ACTIONS_PR_CI=lean): one quick R CMD check, and
# `full-ci` counts on every pull request event but a push. Nothing else moves.
FULL="docs-only=false scope=code profile=full"
PR_CI=lean ACTION=opened case_ "lean, opened: one quick check"         "$Q" pull_request '[]' r-cmd-check auto "$C"
PR_CI=lean ACTION=synchronize case_ "lean, push: one quick check"      "$Q" pull_request '[]' sanitizers auto "$C"
PR_CI=lean ACTION=synchronize case_ "lean, profile full: the same"     "$Q" pull_request '[]' valgrind full "$C"
PR_CI=lean ACTION=synchronize case_ "lean, file rules off: the same"   "$Q" pull_request '[]' fuzz "" "$C" "" false
PR_CI=lean case_ "lean, pull_request_target: the same"                 "$Q" pull_request_target '[]' fuzz auto "$C"
PR_CI=lean ACTION=synchronize case_ "lean, docs change: nothing"       "docs-only=true scope=docs profile=quick" pull_request '[]' r-cmd-check auto "README.md"
PR_CI=lean ACTION=labeled case_ "lean, full-ci added: full"            "$FULL" pull_request '["full-ci"]' sanitizers auto "$C"
PR_CI=lean ACTION=opened case_ "lean, opened with full-ci: full"       "$FULL" pull_request '["full-ci"]' sanitizers auto "$C"
PR_CI=lean ACTION=labeled case_ "lean, another label beside full-ci: still full" "$FULL" pull_request '["review","full-ci"]' sanitizers auto "$C"
PR_CI=lean ACTION=synchronize case_ "lean, push under full-ci: quick"  "$Q" pull_request '["full-ci"]' sanitizers auto "$C"
PR_CI=lean ACTION=synchronize case_ "lean, push, full-ci and ci:docs: nothing" "docs-only=true scope=docs profile=quick" pull_request '["full-ci","ci:docs"]' sanitizers auto "$C"
PR_CI=lean case_ "lean, schedule: full"                                "$FULL" schedule null rchk auto "$C"
PR_CI=lean case_ "lean, dispatch: full"                                "$FULL" workflow_dispatch null rchk auto "$C"
PR_CI=lean case_ "lean, push to main: unchanged"                       "docs-only=false scope=code profile=quick" push null rchk auto "$C"
PR_CI=lean PRIVATE=true PRIVATE_CI=full ACTION=synchronize case_ "lean, private set to full: quick" "$Q" pull_request '[]' rchk auto "$C"
PR_CI=other ACTION=synchronize case_ "another value: as without it"    "$FULL" pull_request '["full-ci"]' sanitizers auto "$C"
PR_CI=lean ACTION=synchronize KEYS="settle|followup-runners" case_ "lean, push: nothing to settle" "settle=false followup-runners=[]" pull_request '["full-ci"]' sanitizers auto "$C"

# The settle timer: a further push (synchronize) to a pull request whose code
# changed settles, unless the caller's last completed run on the pull request
# failed. Cancelled runs say nothing; any lookup that fails settles.
# `followup-runners` lists the legs that run at once.
K="settle|followup-runners"
S0="settle=false followup-runners=[]" S1="settle=true followup-runners=[]"
ok='{"id":1,"conclusion":"success","head_repository":{"full_name":"o/r"}}'
red='{"id":1,"conclusion":"failure","head_repository":{"full_name":"o/r"}}'
gone='{"id":2,"conclusion":"cancelled","head_repository":{"full_name":"o/r"}}'
fork='{"id":3,"conclusion":"failure","head_repository":{"full_name":"x/r"}}'
self='{"id":99,"conclusion":"failure","head_repository":{"full_name":"o/r"}}'
KEYS=$K ACTION=synchronize case_ "settle: a push, no earlier run"       "$S1" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$ok]" case_ "settle: after a green run"   "$S1" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$red]" case_ "sticky red: after a red run" "$S0" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[${red/failure/timed_out}]" case_ "sticky red: after a timeout" "$S0" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$gone,$red]" case_ "sticky red: a cancelled run says nothing" "$S0" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$gone,$ok]" case_ "settle: cancelled, then green"  "$S1" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$fork,$ok]" case_ "settle: a fork's branch says nothing" "$S1" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$self,$ok]" case_ "settle: this run says nothing"  "$S1" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS=deny case_ "settle: both lookups fail"          "$S1" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS=deny ANON_RUNS="[$red]" case_ "sticky red: token denied, anon" "$S0" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize RUNS="[$red]" case_ "settle: odd workflow_ref, no lookup" "$S1" pull_request '[]' sanitizers auto "$C" "weird"
KEYS=$K ACTION=opened case_ "no settle: a pull request's first run"    "$S0" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=reopened case_ "no settle: reopened"                     "$S0" pull_request '[]' sanitizers auto "$C"
KEYS=$K ACTION=labeled case_ "no settle: a label change"                "$S0" pull_request '["full-ci"]' sanitizers auto "$C"
KEYS=$K case_ "no settle: schedule"                                      "$S0" schedule null sanitizers auto "$C"
KEYS=$K case_ "no settle: dispatch"                                      "$S0" workflow_dispatch null sanitizers auto "$C"
KEYS=$K ACTION=synchronize case_ "no settle: a documentation push"       "$S0" pull_request '[]' sanitizers auto "README.md"
KEYS=$K ACTION=synchronize case_ "no settle: ci:minimal"                 "$S0" pull_request '["ci:minimal"]' r-cmd-check auto "$C"
KEYS=$K ACTION=synchronize case_ "no settle: skip-ci:<name>"             "$S0" pull_request '["skip-ci:sanitizers"]' sanitizers auto "$C"
KEYS=$K ACTION=synchronize PRIVATE=true case_ "no settle: private, one quick check" "$S0" pull_request '[]' r-cmd-check auto "$C"
QR='[{"os": "ubuntu-latest", "r": "release"}]' QC='["clang23"]'
Q1='settle=true followup-runners=["ubuntu-latest/release","clang23"]'
KEYS=$K ACTION=synchronize QR=$QR QC=$QC case_ "follow-up: the quick legs"   "$Q1" pull_request '[]' r-cmd-check auto "$R"
KEYS=$K ACTION=synchronize QR=$QR QC=$QC RUNS="[$red]" case_ "follow-up: none after red" "$S0" pull_request '[]' r-cmd-check auto "$R"
KEYS=$K ACTION=synchronize QR=$QR QC=$QC PUSHED="R/x.R" case_ "follow-up, full-ci: + Windows" \
  'settle=true followup-runners=["ubuntu-latest/release","clang23","windows-latest/release"]' pull_request '["full-ci"]' r-cmd-check auto "$R"
KEYS=$K ACTION=synchronize QR=$QR QC=$QC PUSHED="R/x.R src/a.c" case_ "follow-up, full-ci, src/: + macOS" \
  'settle=true followup-runners=["ubuntu-latest/release","clang23","windows-latest/release","macos-latest/release"]' pull_request '["full-ci"]' r-cmd-check auto "$R"
KEYS=$K ACTION=synchronize QR=$QR QC=$QC PUSHED=deny case_ "follow-up, full-ci, no compare: + macOS" \
  'settle=true followup-runners=["ubuntu-latest/release","clang23","windows-latest/release","macos-latest/release"]' pull_request '["full-ci"]' r-cmd-check auto "$R"
KEYS=$K ACTION=synchronize QR='not json' case_ "follow-up: an unreadable matrix lists none" "$S1" pull_request '[]' r-cmd-check auto "$R"

exit "$failed"
