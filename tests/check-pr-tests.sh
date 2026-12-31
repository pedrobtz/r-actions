#!/usr/bin/env bash
# The pull-request test budget of valgrind.yml and cran-special.yml's rcnst:
# which suites it applies to, and that the file-by-file run starts the
# files a pull request touches first, stops starting files at the budget,
# lists what it did not reach, and fails on a failing file. The two
# workflows carry the same two scripts; this checks they still do. Needs R
# and testthat.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work" <<'PY'
import sys, yaml
wf, out = sys.argv[1], sys.argv[2]
def steps(name, job):
    s = yaml.safe_load(open(f"{wf}/{name}"))["jobs"][job]["steps"]
    return {x["id"]: x["run"] for x in s if "id" in x}
v, r = steps("valgrind.yml", "valgrind"), steps("cran-special.yml", "rcnst")
for k in ("budget", "pr-tests"):
    assert v[k] == r[k], f"the {k} step differs between valgrind.yml and cran-special.yml"
    assert "${{" not in v[k], f"the {k} step interpolates ${{{{ }}}}; pass it through env:"
    open(f"{out}/{k}.sh", "w").write(v[k])
PY

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log" 2>/dev/null; failed=1; fi; }

cp -R "$root/tests/fixtures/pr-tests" "$work/pkg"
budget() {   # budget EVENT: prints the budget the step decides
  ( cd "$work/pkg" && : > "$work/o" && EVENT="$1" PR_BUDGET=5 GITHUB_OUTPUT="$work/o" \
      bash "$work/budget.sh" > "$work/log" 2>&1; sed -n 's/^budget=//p' "$work/o" )
}
check "a push runs the whole suite" '[ "$(budget push)" = 0 ]'
check "a pull request runs under the budget" '[ "$(budget pull_request)" = 5 ]'
echo 'Sys.setenv(X = "1")' >> "$work/pkg/tests/testthat.R"
check "a testthat.R that does more runs the whole suite" '[ "$(budget pull_request)" = 0 ]'
cp "$root/tests/fixtures/pr-tests/tests/testthat.R" "$work/pkg/tests/testthat.R"
# The nosuggests guard around test_check() is fine.
printf 'if (requireNamespace("testthat", quietly = TRUE)) {\n  library(testthat)\n  test_check("prtests")\n}\n' > "$work/pkg/tests/testthat.R"
check "a requireNamespace() guard keeps the budget" '[ "$(budget pull_request)" = 5 ]'
cp "$root/tests/fixtures/pr-tests/tests/testthat.R" "$work/pkg/tests/testthat.R"
echo 'stopifnot(TRUE)' > "$work/pkg/tests/other.R"
check "a script beside testthat.R runs the whole suite" '[ "$(budget pull_request)" = 0 ]'
rm "$work/pkg/tests/other.R"

# The package as R CMD check --no-tests leaves it, under check/.
( cd "$work" && R CMD build --no-manual pkg > build.log 2>&1 && mkdir -p pkg/check && \
  cd pkg/check && R CMD check --no-manual --no-tests ../../prtests_0.0.1.tar.gz > ../../check.log 2>&1 ) ||
  { cat "$work/build.log" "$work/check.log"; exit 1; }

mkdir -p "$work/bin"
printf '#!/bin/sh\nprintf "README.md\\ntests/testthat/test-c.R\\n"\n' > "$work/bin/gh"
chmod +x "$work/bin/gh"
run() {   # run BUDGET RUN_NUMBER: prints the step's exit status
  ( cd "$work/pkg" && rm -rf check/pr-tests && : > "$work/summary" && \
    env PATH="$work/bin:$PATH" GITHUB_STEP_SUMMARY="$work/summary" BUDGET="$1" R_WRAP="" \
      REPO=o/r BASE=b HEAD=h RUN_NUMBER="$2" bash "$work/pr-tests.sh" > "$work/log" 2>&1; echo $? )
}

# Sorted, the files after test-c.R are a, b, fail, slow; run 3 rotates them
# to slow, a, b, fail. test-slow.R outlasts a 1-minute budget.
rc=$(run 1 3)
order=$(paste -sd ' ' - < "$work/pkg/check/pr-tests/order.txt")
check "the file the pull request touches runs first" '[ "$order" = "test-c.R test-slow.R test-a.R test-b.R test-fail.R" ]'
check "the budget stops new files, and that is not a failure" '[ "$rc" = 0 ] && [ "$(wc -l < "$work/pkg/check/pr-tests/manifest.tsv" | tr -d " ")" = 2 ]'
check "the summary names what was not reached" 'grep -q "Not reached: test-a.R test-b.R test-fail.R" "$work/summary"'
check "the output is an .Rout the scans read" '[ -s "$work/pkg/check/pr-tests/tests.Rout" ]'

rm "$work/pkg/tests/testthat/test-slow.R"
export PRTESTS_FAIL=1
rc=$(run 5 0)
check "a failing file fails the step" '[ "$rc" = 1 ] && grep -q "test-fail.R	FAIL" "$work/pkg/check/pr-tests/manifest.tsv"'
check "the files after a failure still run" '[ "$(wc -l < "$work/pkg/check/pr-tests/manifest.tsv" | tr -d " ")" = 4 ]'
unset PRTESTS_FAIL
rc=$(run 5 0)
check "a clean run passes" '[ "$rc" = 0 ]'
# A forked child that exits under valgrind rewinds the script for its parent
# (zusmt#95), so R must have read all of it before the first test runs: one
# definition, and one call on the last line.
check "nothing of the script is left to read while tests run" 'Rscript -e "e <- parse(commandArgs(TRUE)[1], keep.source = TRUE); r <- getSrcref(e); stopifnot(length(e) == 2, identical(deparse(e[[2]]), \"run()\"), r[[2]][3] == length(readLines(commandArgs(TRUE)[1])))" "$work/pkg/check/pr-tests/run.R" > "$work/log" 2>&1'
exit $failed
