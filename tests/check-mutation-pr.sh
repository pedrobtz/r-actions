#!/usr/bin/env bash
# The changed-lines mode of mutation.yml and r-mutation.yml, and
# mutation-review.yml, which posts their survivors. None of them fails a
# job when it is wrong: a chooser that keeps an arid mutant, a review that
# piles a second copy of every comment onto a pull request, or a diff that
# selects no line all end green. So each part checks a known answer.
#
#   select  mutation.yml's "Choose" step on a crafted mull-runner report
#   review  mutation-review.yml against a stand-in `gh`, over several runs
#   mull    Mull's git diff filter on a two-commit fixture (needs Mull: CI)
#   floor   mutation.yml's run and report steps against a stand-in mull-runner:
#           a red suite and a run without mutants fail
#   r       r-mutation.yml's driver on a two-commit fixture package (needs
#           R with mutator, imputesrcref, covr and testthat: CI)
#
# `select`, `review` and `floor` need Python with PyYAML only. Give the parts to run
# as arguments; the default is all of them.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=${KEEP_WORK:-$(mktemp -d)}; [ -n "${KEEP_WORK:-}" ] || trap 'rm -rf "$work"' EXIT; mkdir -p "$work"
fx="$root/tests/fixtures/mutation-pr"
parts=${*:-select review floor mull r}
mkdir -p "$work/bin"

python3 - "$root/.github/workflows" "$work" <<'PY'
import sys, yaml
wf, out = sys.argv[1], sys.argv[2]
mut = yaml.safe_load(open(f"{wf}/mutation.yml"))
steps = mut["jobs"]["mutation"]["steps"]
for s in steps:
    if s.get("id") in ("base", "install", "build", "run", "choose", "survivors"):
        open(f"{out}/mut-{s['id']}.sh", "w").write(s["run"])
# `on` is True to PyYAML.
open(f"{out}/arid.txt", "w").write(mut[True]["workflow_call"]["inputs"]["arid"]["default"])
rev = yaml.safe_load(open(f"{wf}/mutation-review.yml"))
step = next(s for s in rev["jobs"]["review"]["steps"] if s.get("id") == "review")
open(f"{out}/review.py", "w").write(step["run"])
rm = yaml.safe_load(open(f"{wf}/r-mutation.yml"))
step = next(s for s in rm["jobs"]["mutation"]["steps"] if s.get("id") == "mutate")
open(f"{out}/driver.R", "w").write(step["run"])
PY

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }
has() { [[ " $parts " == *" $1 "* ]]; }
# jq-like checks in Python: check FILE EXPRESSION WHAT, with the file's JSON
# as `d`.
check() {
  if python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); sys.exit(0 if eval(sys.argv[2]) else 1)' "$1" "$2"; then
    ok "$3"
  else
    bad "$3: not $2"; sed 's/^/     /' "$1" | head -60
  fi
}
want() {   # want FILE PATTERN WHAT
  if grep -qF -- "$2" "$1"; then ok "$3"; else bad "$3: no \`$2\` in $1"; sed 's/^/     /' "$1" | head -60; fi
}

# --- select -----------------------------------------------------------------

choose() {   # $1: case directory with mull.log; extra env as further arguments
  local d=$1; shift
  ( cd "$d" && env GITHUB_WORKSPACE="$d" GITHUB_OUTPUT="$d/out" RUNNER_TEMP="$d" \
      LOG=mull.log OUT=mull-mutants.json ARID="$(cat "$work/arid.txt")" PRIORITY= \
      MULL_VERSION=0.35.0 CHANGED_LINES=12 "$@" python3 "$work/mut-choose.sh" > "$d/stdout" )
}

if has select || has review; then
  d="$work/select"; mkdir -p "$d/src"
  cp "$fx/c/lib-head.c" "$d/src/lib.c"
  sed "s#@WS@#$d#" "$fx/mull-report.txt" > "$d/mull.log"
  echo 42 > "$d/mull.seconds"
  choose "$d"
  j="$d/mull-mutants.json"
  check "$j" 'd["ran"] == 10' "select: ten mutants, one reported by both test binaries"
  check "$j" '[m["line"] for m in d["mutants"]] == [10, 16, 17]' \
    "select: one mutant on each non-arid changed line, in line order"
  check "$j" 'd["mutants"][0]["operator"] == "cxx_ge_to_gt" and d["mutants"][0]["status"] == "survived"' \
    "select: line 10 shows its survivor, not the mutant one binary kills"
  check "$j" 'd["mutants"][0]["original"] == "if (x >= 1)" and d["mutants"][0]["replacement"] == "if (x > 1)"' \
    "select: the survivor is shown as the line before and after"
  check "$j" 'd["mutants"][1]["original"] == "if (n < 0)" and d["mutants"][1]["replacement"] == "if (n <= 0)"' \
    "select: line 16's boundary survivor"
  check "$j" 'd["mutants"][2]["operator"] == "cxx_remove_void_call" and d["mutants"][2]["status"] == "killed"' \
    "select: removing the error() call is not arid, and one binary killing it is enough"
  check "$j" 'sorted((a["line"], a["operator"]) for a in d["arid"]) == [(17, "cxx_sub_to_add"), (22, "cxx_add_to_sub"), (22, "cxx_replace_scalar_call"), (27, "cxx_remove_negation"), (28, "cxx_remove_void_call")]' \
    "select: the error message's argument, the printf line and the allocation check are arid"
  check "$j" 'd["error"] is None and d["seconds"] == 42 and d["changed_lines"] == 12 and d["tool"] == "mull"' \
    "select: no error, the seconds and the changed-line count carried"
  if python3 -c 'import json, sys; json.loads(open(sys.argv[1]).read().split("mutants=", 1)[1])' "$d/out"; then
    ok "select: the mutants output is one line of JSON"
  else bad "select: the mutants output is not JSON"; fi
  cp "$j" "$work/mull-1.json"

  # The next push adds the test at 1: every mutant of line 10 is now killed,
  # and the line shows its first mutant by priority, the one that survived.
  d2="$work/select-2"; mkdir -p "$d2"; cp -R "$d/src" "$d/mull.seconds" "$d2/"
  sed "s#@WS@#$d2#; s/Survived: Replaced >= with >/Killed: Replaced >= with >/" "$fx/mull-report.txt" > "$d2/mull.log"
  choose "$d2"
  check "$d2/mull-mutants.json" 'd["mutants"][0]["operator"] == "cxx_ge_to_gt" and d["mutants"][0]["status"] == "killed"' \
    "select: a line whose mutants are all killed shows its first by priority"
  cp "$d2/mull-mutants.json" "$work/mull-2.json"

  d3="$work/select-3"; mkdir -p "$d3"; cp -R "$d/src" "$d3/"; : > "$d3/mull.log"
  choose "$d3" RUN_OUTCOME=failure
  check "$d3/mull-mutants.json" 'd["mutants"] == [] and "mull-runner failed" in d["error"]' \
    "select: a failed run is an error in the result, not a failed step"

  d4="$work/select-4"; mkdir -p "$d4"; cp -R "$d/src" "$d4/"; sed "s#@WS@#$d4#" "$fx/mull-report.txt" > "$d4/mull.log"
  choose "$d4" ARID=''
  check "$d4/mull-mutants.json" 'd["arid"] == [] and [m["line"] for m in d["mutants"]] == [10, 16, 17, 22, 27, 28]' \
    "select: an empty arid list skips nothing"

  # The pull-request budget stopped mull-runner before the second binary: the
  # lines it would have mutated are missing, so the result must say it is
  # incomplete, or the review reads them as no longer mutated.
  d5="$work/select-5"; mkdir -p "$d5"; cp -R "$d/src" "$d5/"; sed "s#@WS@#$d5#" "$fx/mull-report.txt" > "$d5/mull.log"
  echo "ctest/second: not run, the 8-minute pull-request budget (pr-mutation-minutes) was spent" > "$d5/mull.budget"
  choose "$d5"
  check "$d5/mull-mutants.json" 'd["error"] and "pr-mutation-minutes" in d["error"] and "ctest/second" in d["error"] and len(d["mutants"]) == 3' \
    "select: a run the budget cut short keeps what it found and says it is incomplete"

  # Both mutation jobs stay inside the pull-request budgets: the job capped
  # by pr-timeout-minutes, and the mutation itself by pr-mutation-minutes.
  python3 - "$root/.github/workflows" > "$work/budgets.txt" <<'PY' || true
import sys, yaml
wf = sys.argv[1]
for name, step in (("mutation.yml", "run"), ("r-mutation.yml", "mutate")):
    w = yaml.safe_load(open(f"{wf}/{name}"))
    inputs = w[True]["workflow_call"]["inputs"]
    job = w["jobs"]["mutation"]
    ok = (inputs.get("pr-timeout-minutes", {}).get("default") == 15
          and "inputs.pr-timeout-minutes" in str(job.get("timeout-minutes"))
          and inputs.get("pr-mutation-minutes", {}).get("default") == 8)
    s = next(s for s in job["steps"] if s.get("id") == step)
    ok = ok and "pr-mutation-minutes" in str(s.get("timeout-minutes", "")) + str(s.get("env", {}))
    print(f"{name} {'ok' if ok else 'missing'}")
PY
  for f in mutation.yml r-mutation.yml; do
    if grep -qx "$f ok" "$work/budgets.txt"; then ok "budgets: $f caps its pull-request job and its mutation"
    else bad "budgets: $f lacks pr-timeout-minutes (15) or pr-mutation-minutes (8)"; fi
  done
fi

# --- review -----------------------------------------------------------------

# A stand-in for `gh api`: earlier comments from $COMMENTS, the diff from
# $FILES, a posted review saved to $REVIEW, every call logged to $CALLS.
cat > "$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = api ] || exit 2
shift
echo "$*" >> "$CALLS"
case "$1" in
  */pulls/comments/*) [ -z "${FAIL_DELETE:-}" ] || exit 1 ;;
  */comments\?*) printf '%s' "$COMMENTS" ;;
  */files\?*) printf '%s' "$FILES" ;;
  */reviews)
    [ -z "${FAIL_POST:-}" ] || { echo '{"message":"Unprocessable Entity"}'; exit 1; }
    cat > "$REVIEW"; echo '{"id": 1}' ;;
  *) exit 2 ;;
esac
STUB
chmod +x "$work/bin/gh"

# The pull request's diff as GitHub gives it: lib.c lines 10 to 28 and R/f.R
# lines 3 to 12.
python3 - "$work/files.json" <<'PY'
import json, sys
c = "@@ -8,4 +8,23 @@ int lib_classify(int x) {\n" + "\n".join("+x" for _ in range(10, 29)) + "\n x\n x\n-y\n x\n"
r = "@@ -1,3 +3,10 @@\n" + "\n".join("+x" for _ in range(3, 13))
json.dump([[{"filename": "src/lib.c", "patch": c}, {"filename": "R/f.R", "patch": r}]], open(sys.argv[1], "w"))
PY

# mutator's side, as r-mutation.yml writes it.
r_result() {   # $1: status of the clamp() boundary mutant
  cat <<JSON
{"tool": "mutator", "version": "0.4.0.9000", "changed_lines": 9, "candidates": 14,
 "mutants": [
  {"file": "R/f.R", "line": 3, "end_line": 3, "col": 7, "operator": "rel_boundary",
   "original": "x > hi", "replacement": "x >= hi", "deleted": false, "status": "$1",
   "covered": true, "source": "if (x > hi) {"},
  {"file": "R/f.R", "line": 12, "end_line": 12, "col": 3, "operator": "arith_swap",
   "original": "x * 2", "replacement": "x / 2", "deleted": false, "status": "killed",
   "covered": true, "source": "x * 2"}],
 "arid": [{"file": "R/f.R", "line": 4, "operator": "stmt_delete", "reason": "inside message()"}],
 "capped": 0, "unmutated": [{"file": "R/u.R", "error": "bidi formatting not allowed"}],
 "seconds": 61, "error": null}
JSON
}

review() {   # $1: case name; sets $d. RESULTS, COMMENTS and the rest from the environment
  d="$work/review-$1"; mkdir -p "$d"; : > "$d/calls"; rm -f "$d/review.json"
  env PATH="$work/bin:$PATH" CALLS="$d/calls" REVIEW="$d/review.json" \
    FILES="${FILES-$(cat "$work/files.json")}" COMMENTS="${COMMENTS:-[[]]}" \
    GH_TOKEN=x REPO=o/r PR=7 HEAD_SHA=abc123 RUN_URL=https://run/1 \
    MAX_COMMENTS="${MAX_COMMENTS:-10}" CAN_WRITE="${CAN_WRITE:-true}" \
    GITHUB_STEP_SUMMARY="$d/summary.md" RESULTS="$RESULTS" \
    python3 "$work/review.py" > "$d/stdout" 2>&1 || { bad "review $1: exit $?"; cat "$d/stdout"; }
  touch "$d/summary.md"
}
results() {   # $1: mull JSON file, $2: mutator JSON text
  python3 -c 'import json, sys; print(json.dumps([open(sys.argv[1]).read(), sys.argv[2]]))' "$1" "$2"
}
# The comments a posted review leaves, as the comments API lists them.
comments_of() {   # $1: review.json, $2: first id; further: extra comment JSON
  python3 - "$@" <<'PY'
import json, sys
rev = json.load(open(sys.argv[1]))
cs = [dict(id=int(sys.argv[2]) + i, user={"login": "github-actions[bot]"}, line=c["line"],
           path=c["path"], body=c["body"]) for i, c in enumerate(rev["comments"])]
cs += [json.loads(x) for x in sys.argv[3:]]
print(json.dumps([cs]))
PY
}

if has review; then
  # First run: three survivors, room for two.
  RESULTS=$(results "$work/mull-1.json" "$(r_result survived)")
  RESULTS="$RESULTS" MAX_COMMENTS=2 review first
  r="$d/review.json"
  if [ -f "$r" ]; then
    check "$r" 'd["commit_id"] == "abc123" and d["event"] == "COMMENT"' "review: one review, a comment on the head commit"
    check "$r" '[(c["path"], c["line"], c["side"]) for c in d["comments"]] == [("R/f.R", 3, "RIGHT"), ("src/lib.c", 10, "RIGHT")]' \
      "review: the cap keeps the first two survivors, each on its line"
    check "$r" 'd["comments"][1]["body"].startswith("`if (x >= 1)` \u2192 `if (x > 1)` survived: no test failed. A test at the boundary would catch it.")' \
      "review: the comment says what changed and what would catch it"
    check "$r" '"1 more survivor(s)" in d["body"] and "https://run/1" in d["body"]' "review: the review body points at the rest"
  else bad "review: the first run posted no review"; fi
  want "$d/summary.md" "| mull 0.35.0 | 12 | 10 | 1 | 2 | 5 | 42 |" "review: the summary's row for Mull"
  want "$d/summary.md" "| mutator 0.4.0.9000 | 9 | 2 | 1 | 1 | 1 | 61 |" "review: the summary's row for mutator"
  want "$d/summary.md" "could not mutate \`R/u.R\`" "review: a file mutator could not mutate is named"
  want "$d/summary.md" "- \`src/lib.c:16\` (mull \`cxx_lt_to_le\`)" "review: the summary lists the survivor past the cap"
  grep -q DELETE "$d/calls" && bad "review: the first run deleted a comment" || ok "review: the first run deletes nothing"

  # Second run: a test at 1 kills line 10's survivor. A user's comment that
  # quotes the marker is not the workflow's, and stays.
  user='{"id": 900, "user": {"login": "someone"}, "line": 3, "path": "R/f.R", "body": "<!-- r-actions:mutation {\"k\":\"x\"} -->"}'
  COMMENTS=$(comments_of "$d/review.json" 101 "$user")
  RESULTS=$(results "$work/mull-2.json" "$(r_result survived)")
  COMMENTS="$COMMENTS" RESULTS="$RESULTS" MAX_COMMENTS=2 review second
  want "$d/calls" "repos/o/r/pulls/comments/102 --method DELETE" "review: the killed survivor's comment is removed"
  if grep -q -e "comments/101 " -e "comments/900 " "$d/calls"; then
    bad "review: a comment that still applies, or a user's, was deleted"
  else ok "review: the still-valid comment and the user's are left alone"; fi
  if [ -f "$d/review.json" ]; then
    check "$d/review.json" '[(c["path"], c["line"]) for c in d["comments"]] == [("src/lib.c", 16)]' \
      "review: the freed slot goes to the survivor the cap held back"
  else bad "review: the second run posted no review"; fi
  want "$d/summary.md" "Earlier survivors: 1 now killed, 1 still survive, 0 not mutated this time" "review: the feedback line"
  want "$d/summary.md" "| killed | \`src/lib.c:10\` | \`if (x >= 1)\` → \`if (x > 1)\` |" "review: the feedback table names what was killed"

  # Third run, nothing new: no review, no deletions.
  COMMENTS=$(comments_of "$work/review-first/review.json" 101 \
    "$(python3 -c 'import json, sys; c = json.load(open(sys.argv[1]))["comments"][0]; print(json.dumps(dict(id=200, user={"login": "github-actions[bot]"}, line=c["line"], path=c["path"], body=c["body"])))' "$d/review.json")")
  COMMENTS="$COMMENTS" RESULTS=$(results "$work/mull-1.json" "$(r_result survived)") MAX_COMMENTS=10 review third
  [ -f "$d/review.json" ] && bad "review: a re-run with nothing new posted a review" || ok "review: a re-run with nothing new posts nothing"
  grep -q DELETE "$d/calls" && bad "review: a re-run with nothing new deleted a comment" || ok "review: and deletes nothing"
  want "$d/summary.md" "No new review: the 3 comment(s) from an earlier run still apply." "review: the summary says why"
  unset COMMENTS

  # A fork's pull request: the token cannot write.
  CAN_WRITE=false RESULTS=$(results "$work/mull-1.json" "$(r_result survived)") review fork
  if grep -q -e POST -e DELETE "$d/calls"; then bad "review: a fork's run wrote"; else ok "review: a fork's run writes nothing"; fi
  want "$d/summary.md" "a pull request from a fork gets a read-only token" "review: the fork's summary says so"
  want "$d/summary.md" "- \`R/f.R:3\` (mutator \`rel_boundary\`)" "review: and still lists the survivors"

  # A survivor on a line outside the diff is listed, not posted.
  files=$(python3 -c 'import json, sys; f = json.load(open(sys.argv[1])); f[0][0]["patch"] = "@@ -8,1 +8,3 @@\n x\n+x\n+x"; print(json.dumps(f))' "$work/files.json")
  FILES="$files" RESULTS=$(results "$work/mull-1.json" "$(r_result survived)") review off-diff
  check "$d/review.json" '[(c["path"], c["line"]) for c in d["comments"]] == [("R/f.R", 3), ("src/lib.c", 10)]' \
    "review: a survivor off the diff is not posted"

  # GitHub refusing the review fails nothing.
  FAIL_POST=1 RESULTS=$(results "$work/mull-1.json" "$(r_result survived)") review refused
  want "$d/summary.md" "Could not post the review comments" "review: a refused review is a summary line"

  # Mull did not finish this time (an install, a build, the budget): its
  # earlier comments were not re-judged, so they stay. mutator finished,
  # and its comment still holds.
  COMMENTS=$(comments_of "$work/review-first/review.json" 101)
  mull_err='{"tool": "mull", "version": "0.35.0", "mutants": [], "ran": 0, "error": "clang and Mull could not be installed (failure): see the job log", "changed_lines": 12, "arid": [], "seconds": null}'
  COMMENTS="$COMMENTS" RESULTS=$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1:]))' "$mull_err" "$(r_result survived)") review unfinished
  grep -q DELETE "$d/calls" && bad "review: a tool that did not finish lost its earlier comments" \
    || ok "review: a tool that did not finish keeps its earlier comments"
  want "$d/summary.md" "1 not mutated this time" "review: the unfinished tool's comment is listed as not mutated"
  unset COMMENTS

  # Every mutation job skipped: nothing to do, no call made.
  RESULTS='["", ""]' review skipped
  [ -s "$d/calls" ] && bad "review: a skipped run called the API" || ok "review: a skipped run makes no call"

  # No survivors anywhere: the summary says so, and nothing is posted.
  python3 -c 'import json, sys; d = json.load(open(sys.argv[1])); [m.update(status="killed") for m in d["mutants"]]; json.dump(d, open(sys.argv[2], "w"))' \
    "$work/mull-2.json" "$work/mull-clean.json"
  RESULTS=$(results "$work/mull-clean.json" "$(r_result killed)") review clean
  want "$d/summary.md" "| mull 0.35.0 | 12 | 10 | 3 | 0 |" "review: a clean run's row"
  want "$d/summary.md" "No mutant of the changed lines survived." "review: a clean run says so"
  grep -q POST "$d/calls" && bad "review: a clean run posted" || ok "review: a clean run posts nothing"
fi

# --- floor ------------------------------------------------------------------

if has floor; then
  d="$work/floor"; mkdir -p "$d/src"
  sed "s#@WS@#$d#" "$fx/mull-report.txt" > "$d/report.txt"
  # Like mull-runner: non-zero when a mutant survives, a report or none.
  printf '#!/bin/sh\ncat "$REPORT"\nexit 1\n' > "$work/bin/mull-stub"; chmod +x "$work/bin/mull-stub"
  floor() {   # floor TEST-EXIT REPORT MIN: leaves $status
    printf '#!/bin/sh\nexit %s\n' "$1" > "$d/driver"; chmod +x "$d/driver"
    status=0; : > "$d/summary"
    ( cd "$d" && export GITHUB_WORKSPACE="$d" RUNNER_TEMP="$d" GITHUB_STEP_SUMMARY="$d/summary" \
        REPORT="$2" MULL_RUNNER="$work/bin/mull-stub" TESTS=driver BUDGET=0 MIN_MUTANTS="$3"
      mkdir -p tmp && RUNNER_TEMP="$d/tmp" bash -e "$work/mut-run.sh" && bash -e "$work/mut-survivors.sh" ) \
      > "$d/log" 2>&1 || status=$?
  }
  floor 0 "$d/report.txt" 1
  [ "$status" = 0 ] && ok "floor: survivors are reported, not failed" || { bad "floor: exit $status"; cat "$d/log"; }
  floor 3 "$d/report.txt" 1
  [ "$status" != 0 ] && ok "floor: a suite that fails unmutated fails the job" || bad "floor: a red suite passed"
  want "$d/log" "::error::driver fails unmutated" "floor: and is named"
  floor 0 /dev/null 1
  [ "$status" != 0 ] && ok "floor: a run without mutants fails" || bad "floor: no mutants passed"
  want "$d/log" "::error::0 mutants were reported, fewer than min-mutants (1)" "floor: and says why"
  floor 0 /dev/null 0
  [ "$status" = 0 ] && ok "floor: min-mutants: 0 allows none, as on a pull request" || { bad "floor: 0 failed"; cat "$d/log"; }
  floor 0 "$d/report.txt" 500
  [ "$status" != 0 ] && ok "floor: fewer than min-mutants fails" || bad "floor: below the floor passed"
fi

# --- mull -------------------------------------------------------------------

if has mull; then
  d="$work/mull"; mkdir -p "$d/src" "$d/tmp"
  (
    cd "$d"
    git init -q -b main . && git config user.email t@example.org && git config user.name t
    cp "$fx/c/lib-base.c" src/lib.c && cp "$fx/c/test.c" . && git add . && git commit -qm base
    cp "$fx/c/lib-head.c" src/lib.c && git commit -qam head
  )
  base=$(git -C "$d" rev-parse HEAD~1)
  envf="$d/env"; : > "$envf"
  ( cd "$d" && GITHUB_ENV="$envf" RUNNER_TEMP="$d/tmp" LLVM=18 MULL=0.35.0 bash "$work/mut-install.sh" ) \
    || { echo "FAIL mull: Mull did not install"; exit 1; }
  while IFS= read -r kv; do [ -n "$kv" ] && export "${kv%%=*}=${kv#*=}"; done < "$envf"
  ( cd "$d" && GITHUB_WORKSPACE="$d" GITHUB_ENV="$envf" RUNNER_TEMP="$d/tmp" INCLUDE="" \
      EXCLUDE=".*/test\.c" TIMEOUT=10000 MUTATORS="" DIFF_REF="$base" \
      BUILD='$MULL_CC -c src/lib.c -o lib.o && $MULL_CC -c test.c -o test.o && $MULL_CC lib.o test.o -o mtest' \
      bash "$work/mut-build.sh" > "$d/build.log" 2>&1 ) \
    || { echo "FAIL mull: the build failed"; cat "$d/build.log"; exit 1; }
  want "$d/tmp/mull.yml" "gitDiffRef: $base" "mull: the configuration names the merge base"
  want "$d/tmp/mull.yml" "  - negate_mutator" "mull: a changed-lines run widens the default mutators"
  while IFS= read -r kv; do [ -n "$kv" ] && export "${kv%%=*}=${kv#*=}"; done < "$envf"
  ( cd "$d" && RUNNER_TEMP="$d/tmp" TESTS=mtest bash "$work/mut-run.sh" > "$d/run.log" 2>&1 ) \
    || { echo "FAIL mull: the run step failed"; cat "$d/run.log"; exit 1; }
  cp "$d/tmp/mull.seconds" "$d/" 2>/dev/null || true
  choose "$d" CHANGED_LINES=""
  j="$d/mull-mutants.json"
  check "$j" 'd["ran"] > 0 and all(m["line"] >= 10 for m in d["mutants"]) and all(a["line"] >= 10 for a in d["arid"])' \
    "mull: the diff filter keeps only the changed lines (line 8, unchanged, has no mutant)"
  check "$j" 'any(m["line"] == 10 and m["status"] == "survived" and m["replacement"] == "if (x > 1)" for m in d["mutants"])' \
    "mull: \`x >= 1\` -> \`x > 1\`, untested at 1, survives"
  check "$j" 'any(m["line"] == 16 and m["status"] == "survived" for m in d["mutants"])' \
    "mull: \`n < 0\` -> \`n <= 0\`, untested at 0, survives"
  check "$j" 'not any(m["line"] in (22, 27, 28) for m in d["mutants"])' \
    "mull: the printf line and the allocation check are arid"
  check "$j" 'd["error"] is None and isinstance(d["seconds"], int)' "mull: no error, and the build and run timed"
fi

# --- r ----------------------------------------------------------------------

if has r; then
  d="$work/r"; p="$d/pkg"; mkdir -p "$p"
  cp -R "$fx/rpkg/." "$p/"
  rm "$p/R/f-base.R"; cp "$fx/rpkg/R/f-base.R" "$p/R/f.R"
  (
    cd "$p"
    git init -q -b main . && git config user.email t@example.org && git config user.name t
    git add . && git commit -qm base
    cp "$fx/rpkg/R/f.R" R/f.R && git commit -qam head
  )
  base=$(git -C "$p" rev-parse HEAD~1)
  ( cd "$d" && PKG="$p" BASE="$base" OUT="$d/r.json" CORES=2 Rscript "$work/driver.R" > "$d/r.log" 2>&1 ) \
    || { bad "r: the driver failed"; cat "$d/r.log"; }
  j="$d/r.json"
  if [ -f "$j" ]; then
    check "$j" 'd["error"] is None and d["changed_lines"] > 0' "r: the driver ran on the diff from the merge base"
    check "$j" 'any(m["line"] == 3 and m["operator"] == "rel_boundary" and m["original"] == "x > hi" and m["replacement"] == "x >= hi" and m["status"] == "survived" for m in d["mutants"])' \
      "r: \`x > hi\` -> \`x >= hi\`, untested at hi, survives"
    check "$j" 'not any(m["line"] == 4 for m in d["mutants"]) and any(a["line"] == 4 for a in d["arid"])' \
      "r: the message() line is arid"
    check "$j" 'any(m["line"] == 12 and m["status"] == "killed" for m in d["mutants"])' \
      "r: the doubling, tested, is killed"
    check "$j" 'not any(m["line"] == 7 for m in d["mutants"])' "r: the unchanged line 7 is not mutated"
    check "$j" 'len({m["line"] for m in d["mutants"]}) == len(d["mutants"])' "r: one mutant per line"
  else bad "r: no result written"; cat "$d/r.log"; fi
fi

exit $failed
