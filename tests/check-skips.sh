#!/usr/bin/env bash
# r-cmd-check.yml's `fail-on-skips`: the wiring of its step in the three jobs
# that carry it, and the script on what testthat really prints. The suite
# below is checked with R CMD check in a UTF-8 and in a C locale, because the
# list's bullets and rules differ, and it holds the shapes that break a
# parser: a wrapped reason, a wrapped list of places, and a reason that has
# parentheses and a colon of its own.
#
# Needs R and testthat.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/r-cmd-check.yml" "$work/gate.sh" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
inputs = wf[True]["workflow_call"]["inputs"]
assert inputs["fail-on-skips"]["default"] is False and inputs["allowed-skips"]["default"] == "", \
    "the gate is on by default"
NAME, runs = "Fail on any unexpected skipped test", {}
for job, body in wf["jobs"].items():
    for i, s in enumerate(body.get("steps", [])):
        if s.get("name") == NAME:
            assert s["if"] == "inputs.fail-on-skips", f"{job}: runs when it was not asked for"
            assert s["env"] == {"ALLOWED": "${{ inputs.allowed-skips }}"} and "${{" not in s["run"], \
                f"{job}: the list does not reach the script through env"
            assert "check" in str(body["steps"][:i]).lower(), f"{job}: runs before the check"
            runs[job] = s["run"]
assert set(runs) == {"runners", "containers", "nold"}, f"the step is in {sorted(runs)}"
assert len(set(runs.values())) == 1, "the script differs between jobs"
open(sys.argv[2], "w").write(runs["runners"])
print("ok   wiring: runners, containers, nold, one script")
PY

pkg() {   # pkg <dir>: a package without tests
  mkdir -p "$1/R" "$1/tests/testthat"
  printf '%s\n' 'Package: skipfixture' 'Version: 0.0.1' 'Title: What Skips Look Like' \
    'Description: A fixture.' 'Authors@R: person("A", "B", email = "a@example.com", role = c("aut", "cre"))' \
    'License: MIT' 'Encoding: UTF-8' 'Suggests: testthat (>= 3.0.0)' 'Config/testthat/edition: 3' > "$1/DESCRIPTION"
  echo 'export(f)' > "$1/NAMESPACE"
  echo 'f <- function() 1' > "$1/R/f.R"
  printf '%s\n' 'library(testthat)' 'library(skipfixture)' 'test_check("skipfixture")' > "$1/tests/testthat.R"
}
pkg "$work/some/p"
cat > "$work/some/p/tests/testthat/test-a.R" <<'R'
test_that("a", { skip_on_cran(); expect_equal(f(), 1) })
test_that("b", { skip_on_os(c("linux", "mac", "windows")); expect_equal(f(), 1) })
test_that("c", { skip_if_not_installed("nosuchpackage"); expect_equal(f(), 1) })
test_that("d", skip("a long reason, with (parentheses): and more words than fit on one line of eighty columns, so it wraps"))
for (i in 1:14) test_that(paste("g", i), skip("many places"))
test_that("ok", expect_equal(f(), 1))
R
pkg "$work/none/p"
echo 'test_that("ok", expect_equal(f(), 1))' > "$work/none/p/tests/testthat/test-a.R"
pkg "$work/quiet/p"
echo 'test_that("ok", { skip("unseen"); expect_equal(f(), 1) })' > "$work/quiet/p/tests/testthat/test-a.R"
sed -i.bak 's/test_check("skipfixture")/test_check("skipfixture", reporter = "silent")/' "$work/quiet/p/tests/testthat.R"
rm "$work/quiet/p/tests/testthat.R.bak"
mkdir -p "$work/some-c"; cp -R "$work/some/p" "$work/some-c/p"

# The four checks, side by side. No NOT_CRAN, as in the containers.
unset NOT_CRAN
for c in some some-c none quiet; do
  ( cd "$work/$c"; mkdir check
    case "$c" in *-c) export LC_ALL=C ;; *) export LC_ALL=C.UTF-8 ;; esac
    R CMD build p && R CMD check --no-manual --no-codoc -o check skipfixture_0.0.1.tar.gz ) > "$work/$c.log" 2>&1 &
done
wait
for c in some some-c none quiet; do
  ls "$work/$c"/check/*.Rcheck/tests/testthat.Rout > /dev/null || { cat "$work/$c.log"; exit 1; }
done

failed=0
# gate <case> <allowed> <want exit> <text>
gate() {
  local rc=0
  (cd "$work/$1" && ALLOWED="$2" bash --noprofile --norc -eo pipefail "$work/gate.sh") > "$work/out" 2>&1 || rc=$?
  if [ "$rc" != "$3" ] || ! grep -qF -- "$4" "$work/out"; then
    echo "FAIL $1, allowing '${2//$'\n'/, }': exit $rc, want $3 and '$4'"; sed 's/^/     /' "$work/out"; failed=1
  else
    echo "ok   $1: $4"
  fi
}
all=$'  # expected\nOn CRAN\n\nOn (Linux|Mac|Windows)\n\\{nosuchpackage\\} is not installed\na long reason, .*, so it wraps  \nmany places'
for c in some some-c; do
  gate "$c" "$all" 0 "Every skip is in the allow-list."
  gate "$c" "$all" 0 $'14\tmany places'
  gate "$c" "$all" 0 $'1\ta long reason, with (parentheses): and more words than fit on one line of eighty columns, so it wraps'
  gate "$c" "" 1 "Tests were skipped for reasons not in allowed-skips"
  # Every reason but one, and a reason matched only in part.
  gate "$c" "${all/On CRAN/}" 1 "On CRAN"
  gate "$c" "${all/many places/many}" 1 "many places"
done
gate none "" 0 "No test was skipped."
gate quiet "unseen" 1 "no testthat count"
mkdir -p "$work/no-tests/check/p.Rcheck"
gate no-tests "" 1 "no testthat count"

# A count without its list: an older testthat, or a reporter that leaves it out.
mkdir -p "$work/unlisted/check/p.Rcheck/tests"
printf '> test_check("p")\n[ FAIL 0 | WARN 0 | SKIP 2 | PASS 5 ]\n> \n' > "$work/unlisted/check/p.Rcheck/tests/testthat.Rout"
gate unlisted ".*" 1 "counted 2 skipped tests and gave reasons for 0"
# Two suites in one package are added up.
mkdir -p "$work/two/check/p.Rcheck/tests"
for i in 1 2; do sed "s/On CRAN/Reason $i/" "$work"/some/check/*.Rcheck/tests/testthat.Rout > "$work/two/check/p.Rcheck/tests/t$i.Rout"; done
gate two "$all"$'\nReason 1' 1 "Reason 2"
exit "$failed"
