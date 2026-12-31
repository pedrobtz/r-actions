#!/usr/bin/env bash
# gctorture.yml's `shards`: the jobs the matrix makes for each number, and that
# over those jobs every test of a suite runs once, on the line it was on. The
# oracle is the unsplit suite, run by testthat itself. Needs R and testthat.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/gctorture.yml" "$work" <<'PY'
import json, re, sys, yaml
wf, out = sys.argv[1], sys.argv[2]
job = yaml.safe_load(open(wf))["jobs"]["gctorture"]
step = next(s for s in job["steps"] if s.get("id") == "shard")
assert "${{" not in step["run"], "the shard step interpolates ${{ }}; pass it through env:"
open(f"{out}/shard.R", "w").write(step["run"])
table = json.loads(re.search(r"fromJSON\('(.*?)'\)", job["strategy"]["matrix"]["shard"]).group(1))
assert table[0] == [1], "a run that is not split is one job"
for n, jobs in enumerate(table[1:], 1):
    assert jobs == list(range(1, n + 1)), f"shards: {n} makes the jobs {jobs}"
assert len(table) == 17, "1 to 16 shards"
print("ok   the matrix has jobs 1 to n for every n up to 16")
PY

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failed=1; fi; }

mkdir -p "$work/pkg/tests/testthat"
t="$work/pkg/tests/testthat"
cat > "$t/test-a.R" <<'R'
# A comment, and a helper that the tests need.
double <- function(x) x * 2
makes_test <- function(n) test_that(paste("made", n), expect_equal(double(n), 2 * n))

test_that("one", {
  expect_equal(double(1), 2)
})
test_that("two", expect_equal(double(2), 4)); test_that("three", {
  expect_equal(double(3), 6)
})

for (i in 1:2) {
  test_that(paste("loop", i), expect_equal(double(i), 2 * i))
}
if (TRUE) testthat::test_that("text", {
  expect_equal(nchar("é
  # not a comment"), 19)
})
R
cat > "$t/test-b.R" <<'R'
describe("a thing", {
  it("works", expect_true(TRUE))
  it("works again", expect_true(TRUE))
})
test_that("last", expect_true(TRUE))
R
cat > "$t/test-made.R" <<'R'
lapply(1:2, function(n) eval(call("test_that", paste("odd", n), quote(expect_true(TRUE)))))
R
echo '# nothing here' > "$t/test-empty.R"
echo 'helper <- 1' > "$t/helper-x.R"

# Every test that ran, as file:line:name, from testthat's own results.
cat > "$work/run.R" <<'R'
r <- testthat::test_dir(commandArgs(TRUE)[1], reporter = "silent", stop_on_failure = TRUE)
for (x in r) for (e in x$results) {
  cat(x$file, if (is.null(e$srcref)) 0 else e$srcref[1], paste(x$context, x$test), "\n", sep = ":")
}
R
ran() { Rscript "$work/run.R" "$1/tests/testthat"; }
ran "$work/pkg" | sort > "$work/whole"
cat "$work/whole"
check "the fixture suite has its eleven results" '[ "$(wc -l < "$work/whole")" -eq 11 ]'

parts() {   # $1: number of jobs. Runs each and leaves the results in parts-$1
  local n=$1 k d
  for k in $(seq "$n"); do
    d="$work/part-$n-$k"; cp -R "$work/pkg" "$d"
    ( cd "$d" && SHARD=$k SHARDS=$n Rscript "$work/shard.R" ) > "$d/said"
    if [ -n "$(ls "$d/tests/testthat"/test* 2>/dev/null)" ]; then ran "$d"; fi
  done | sort > "$work/parts-$n"
}
pids=()
for n in 1 2 3 4 10; do parts "$n" & pids+=("$!"); done
for p in "${pids[@]}"; do wait "$p"; done
for n in 1 2 3 4 10; do
  check "$n jobs: each test once, on its own line" 'diff "$work/whole" "$work/parts-$n"'
done
d="$work/part-10-10"
check "more jobs than tests is said" 'grep -q "::warning::10 jobs for 9 tests" "$d/said"'
check "a job without a test has no test file" '[ -z "$(ls "$d/tests/testthat"/test* 2>/dev/null)" ]'
d="$work/part-4-2"
check "a job says how many tests it has" 'grep -qx "Job 2 of 4: 2 of 9 tests" "$d/said"'
check "a file with none of its tests is gone" '[ ! -e "$d/tests/testthat/test-made.R" ]'
check "a helper file stays" '[ -e "$d/tests/testthat/helper-x.R" ]'

# --- min-tests ----------------------------------------------------------------
# The real run step, at a step wide enough to be quick. `mktemp --suffix` and
# `timeout` are GNU's, so a stub stands in for the first and no budget is set.
python3 - "$root/.github/workflows/gctorture.yml" "$work" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["gctorture"]["steps"]
open(f"{sys.argv[2]}/run.sh", "w").write(next(s for s in steps if s.get("id") == "run")["run"])
PY
mkdir -p "$work/bin" "$work/min/tests/testthat"
printf '#!/bin/sh\necho "%s/script.R"\n' "$work" > "$work/bin/mktemp"; chmod +x "$work/bin/mktemp"
printf 'Package: minpkg\nVersion: 0.0.1\nTitle: T\nDescription: D.\nLicense: MIT\n' > "$work/min/DESCRIPTION"
: > "$work/min/NAMESPACE"
cat > "$work/min/tests/testthat/test-a.R" <<'R'
test_that("one", expect_true(TRUE))
test_that("two", expect_true(TRUE))
test_that("three", skip("not here"))
R
torture() {   # torture MIN SHARDS: leaves $status and the log
  status=0
  ( cd "$work/min" && env PATH="$work/bin:$PATH" EVENT=schedule STEP=1000000 BUDGET=0 PR_BUDGET=0 \
      MIN_TESTS="$1" SHARDS="$2" bash -e "$work/run.sh" ) > "$work/log" 2>&1 || status=$?
}
torture 0 1; check "no floor: the run passes and says how many ran" '[ "$status" -eq 0 ] && grep -q "^2 tests ran and 1 were skipped" "$work/log"'
torture 2 1; check "as many as the floor passes" '[ "$status" -eq 0 ]'
torture 3 1; check "a skipped test does not count towards the floor" '[ "$status" -ne 0 ] && grep -q "::error::2 tests ran under gctorture, fewer than the 3" "$work/log"'
torture 5 2; check "a job of two must run half of it" '[ "$status" -eq 0 ]'

exit "$failed"
