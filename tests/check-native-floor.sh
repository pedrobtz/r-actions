#!/usr/bin/env bash
# coverage.yml: the floors of the native job, over the files its table kept,
# and the badge push, which retries when the branch moved and stops at once
# when a rule refuses the commit.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/coverage.yml" "$work" <<'PY'
import sys, yaml
jobs = yaml.safe_load(open(sys.argv[1]))["jobs"]
steps = {s["id"]: s["run"] for j in jobs.values() for s in j.get("steps", []) if "id" in s and "run" in s}
for k in ("native-floor", "badge-push"):
    assert "${{" not in steps[k], f"the {k} step interpolates; pass it through env:"
    open(f"{sys.argv[2]}/{k}.sh", "w").write(steps[k])
PY

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }

# 90 of 100 lines and 50 of 100 branches in a.c, 10 of 100 lines in b.c,
# which has no branches; vendor/x.c is not in the table.
mkdir "$work/n"
printf 'a.c\t90.00\t100\t50.00\t100\nb.c\t10.00\t100\t-\t-\nvendor/x.c\t0.00\t9000\t0.00\t9000\n' > "$work/n/native-coverage.tsv"
printf 'a.c\nb.c\n' > "$work/shown"
floor() {   # floor LINES BRANCHES: prints the exit status
  ( cd "$work/n"; rc=0; LINE_FLOOR=$1 BRANCH_FLOOR=$2 SHOWN="$work/shown" GITHUB_STEP_SUMMARY="$work/summary" \
      bash "$work/native-floor.sh" > "$work/log" 2>&1 || rc=$?; echo $rc )
}
check "at the floor passes" '[ "$(floor 50 50)" = 0 ]'
check "the summary has figure and floor" 'grep -q "line coverage: 50.00% of 200, floor 50%" "$work/summary"'
check "lines below the floor fail" '[ "$(floor 50.5 0)" = 1 ] && grep -q "::error::native line" "$work/log"'
check "branches below the floor fail" '[ "$(floor 0 51)" = 1 ] && grep -q "::error::native branch" "$work/log"'
: > "$work/shown"
check "no file to measure fails" '[ "$(floor 1 0)" = 1 ]'

# The badge push, against a bare repository whose hook refuses it.
export GIT_CONFIG_GLOBAL=/dev/null GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
push() {   # push HOOK_MESSAGE TIMES: prints the exit status; the hook refuses the first TIMES pushes
  rm -rf "$work/o.git" "$work/c" "$work/count"
  git init -q --bare "$work/o.git"
  git init -q "$work/c"
  ( cd "$work/c"; git checkout -q -b main; git commit -q --allow-empty -m one
    git remote add origin "$work/o.git"; git push -q origin main; echo svg > badge.svg )
  printf '#!/bin/sh\necho x >> "%s"\n[ "$(wc -l < "%s")" -gt %s ] || { echo "%s" >&2; exit 1; }\n' \
    "$work/count" "$work/count" "$2" "$1" > "$work/o.git/hooks/pre-receive"
  chmod +x "$work/o.git/hooks/pre-receive"
  ( cd "$work/c"; rc=0; PCT=90 BADGE=badge.svg BADGE_BRANCH="" GITHUB_REF_NAME=main \
      bash "$work/badge-push.sh" > "$work/log" 2>&1 || rc=$?; echo $rc )
}
tries() { wc -l < "$work/count" | tr -d ' '; }
check "a rejected push is retried" '[ "$(push "fetch first" 1)" = 0 ] && [ "$(tries)" = 2 ]'
check "a rule is not retried" '[ "$(push "error: GH013: Repository rule violations found for refs/heads/main." 9)" = 1 ] && [ "$(tries)" = 1 ]'
check "the error names badge-branch" 'grep -q "::error::.*badge-branch" "$work/log" && ! grep -q "moved while" "$work/log"'
exit $failed
