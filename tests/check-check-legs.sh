#!/usr/bin/env bash
# r-cmd-check.yml's two opt-in legs: the shuffled test run fails on an order
# dependence and repeats from its seed (#148), and `manual: true` drops
# --no-manual and typesets an Rd (#163). Needs R with testthat; the PDF part
# runs when pdflatex is there, or fails without it when CHECK_LATEX=1.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/r-cmd-check.yml" "$work" <<'PY'
import sys, yaml, re
wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["runners"]["steps"]
by = {s["id"]: s for s in steps if "id" in s}
open(f"{sys.argv[2]}/shuffle.R", "w").write(by["shuffle"]["run"])
check = next(s for s in steps if "check-r-package@" in str(s.get("uses", "")))["with"]
inputs = wf.get("on", wf.get(True))["workflow_call"]["inputs"]
# The expression a manual row gives each of the two, on the defaults.
with open(f"{sys.argv[2]}/args.R", "w") as f:
    for k, i in (("args", "args"), ("build_args", "build-args")):
        fmt = re.search(r"format\('(.*?)', inputs\." + i + r"\) \|\| inputs\." + i, check[k]).group(1)
        f.write(f"{k} <- {fmt.replace('{0}', inputs[i]['default'])}\n")
    f.write('stopifnot(identical(args, "--as-cran"), identical(build_args, character()))\n')
PY

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }
check "a manual row keeps every argument but --no-manual" 'Rscript "$work/args.R" > "$work/log" 2>&1'

pkg="$work/shuf"; mkdir -p "$pkg/tests/testthat" "$pkg/man"
printf 'Package: shuf\nVersion: 0.0.1\nTitle: Test Fixture\nDescription: A fixture.\nLicense: GPL-3\nAuthors@R: person("A", "B", email = "a@example.com", role = c("aut", "cre"))\n' > "$pkg/DESCRIPTION"
: > "$pkg/NAMESPACE"
{ echo 'test_that("sets", { options(shuf = 1); expect_true(TRUE) })'
  for i in 1 2 3 4 5 6; do echo "test_that(\"needs $i\", { cat(\"ran $i\\n\"); expect_equal(getOption(\"shuf\"), 1) })"; done
} > "$pkg/tests/testthat/test-order.R"
shuffle() { ( cd "$pkg"; rc=0; TESTTHAT_PARALLEL=false GITHUB_RUN_ID="$1" Rscript "$work/shuffle.R" > "$work/log" 2>&1 || rc=$?; echo $rc ); }
order() { grep -oE 'ran [0-9]' "$work/log" | paste -sd ' ' -; }
check "an order dependence fails, and the log says how to repeat it" \
  '[ "$(shuffle 53038711046)" = 1 ] && grep -q "::error::.*set.seed(711046)" "$work/log"'
first=$(order); shuffle 53038711046 > /dev/null
check "the same run repeats the order" '[ -n "$first" ] && [ "$(order)" = "$first" ]'
shuffle 53038711047 > /dev/null
check "another run has another order" '[ "$(order)" != "$first" ]'
sed -i.bak '1d; s/expect_equal.*/expect_true(TRUE) })/' "$pkg/tests/testthat/test-order.R"; rm "$pkg/tests/testthat/test-order.R.bak"
check "independent tests pass" '[ "$(shuffle 1)" = 0 ]'

if command -v pdflatex > /dev/null || [ "${CHECK_LATEX:-0}" = 1 ]; then
  rd() { printf '\\name{f}\n\\alias{f}\n\\title{The %s parameter}\n\\description{D.}\n' "$1" > "$pkg/man/f.Rd"; }
  pdf() { ( cd "$work"; rc=0; R CMD Rd2pdf --force --no-preview -o "$work/m.pdf" "$pkg" > "$work/log" 2>&1 || rc=$?; echo $rc ); }
  sed -i.bak 's/^Version/Encoding: UTF-8\nVersion/' "$pkg/DESCRIPTION"; rm "$pkg/DESCRIPTION.bak"
  rd '\eqn{\lambda}{lambda}'
  check "an Rd with \\eqn{\\lambda} typesets" '[ "$(pdf)" = 0 ] && [ -s "$work/m.pdf" ]'
  rd 'λ'
  check "an Rd with a raw λ does not" '[ "$(pdf)" != 0 ]'
fi
exit $failed
