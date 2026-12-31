#!/usr/bin/env bash
# ci-minutes.yml's two steps against a stub gh: what each job's minutes are
# counted as, what is left out, and that the issue is updated, not repeated.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/ci-minutes.yml" "$work" <<'PY'
import sys, yaml, json
for s in yaml.safe_load(open(sys.argv[1]))["jobs"]["ci-minutes"]["steps"]:
    open(f"{sys.argv[2]}/{s['id']}.sh", "w").write(s["run"])
w = sys.argv[2]
def dump(name, x): json.dump(x, open(f"{w}/{name}", "w"))
repo = lambda n, **k: {"full_name": f"o/{n}", "archived": False, "fork": False, "private": False, **k}
dump("repos.json", [repo("a"), repo("gone"), repo("old", archived=True), repo("copy", fork=True), repo("secret", private=True)])
run = lambda i, event, shared: {"node_id": i, "event": event, "name": "ci", "created_at": "2026-12-30T10:00:00Z",
    "run_started_at": "2026-12-30T10:00:00Z", "referenced_workflows": [{"path": "x"}] if shared else []}
dump("runs.json", {"total_count": 3, "workflow_runs": [run("PR", "pull_request", True), run("CRON", "schedule", False), run("BOT", "dynamic", False)]})
job = lambda name, a, b, c="SUCCESS": {"name": name, "startedAt": a and f"2026-12-30T{a}:00Z", "completedAt": b and f"2026-12-30T{b}:00Z", "conclusion": c}
node = lambda i, *jobs: {"id": i, "checkSuite": {"checkRuns": {"totalCount": len(jobs), "nodes": list(jobs)}}}
dump("graphql.json", {"data": {"nodes": [
    node("PR", job("check / macos-latest (release)", "10:07", "10:27"), job("check / nold", "10:07", "11:07", "SKIPPED"),
         job("mine (1)", "10:10", "10:15", "FAILURE"), job("mine (2)", "10:10", "10:16"), job("still going", "10:10", None, None)),
    node("CRON", job("a|b `c`", "10:01", "10:41")),
    node("BOT", job("deploy", "10:01", "10:03"))]}})
PY

mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'SH'
#!/bin/sh
echo "$*" >> "$WORK/calls"
case "$*" in
  "api graphql"*) cat "$WORK/graphql.json" ;;
  "api users/o/repos"*) cat "$WORK/repos.json" ;;
  "api repos/o/a/"*) cat "$WORK/runs.json" ;;
  "api repos/o/gone/"*) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  "api repos/o/home/issues?state=open&creator=github-actions%5Bbot%5D&per_page=100") cat "$WORK/issues.json" ;;
  "issue list"*) echo "[]" ;;   # what it answers for an app's issues
  "issue "*) ;;
  *) echo "unexpected: $*" >&2; exit 1 ;;
esac
SH
chmod +x "$work/bin/gh"

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log" "$work/ci-minutes.md" 2>/dev/null; failed=1; fi; }
count() {   # count REPOSITORIES: prints the exit status
  ( cd "$work"; rm -f ci-minutes.md; : > calls; rc=0
    env PATH="$work/bin:$PATH" WORK="$work" RUNNER_TEMP="$work" GITHUB_STEP_SUMMARY="$work/summary" \
      OWNER=o DAYS=7 REPOSITORIES="$1" bash "$work/count.sh" > "$work/log" 2>&1 || rc=$?; echo $rc )
}
check "the count runs" '[ "$(count "")" = 0 ]'
# 20 + 5 + 6 on the pull request, 11 of them its own; 40 scheduled; 2 other.
check "each event has its minutes; skipped and unfinished jobs have none" \
  'grep -qF "| a | 73 | 31 | 11 | 0 | 40 | 0 | 2 | 20 | 7 |" "$work/ci-minutes.md"'
check "a matrix is one line" 'grep -qF "| a | ci | mine | 11 |" "$work/ci-minutes.md"'
check "a job name cannot break the table" 'grep -qF "a\\|b '"'c'"' | 40 |" "$work/ci-minutes.md"'
check "archived, forked and private repositories are not read" '! grep -qE "o/(old|copy|secret)" "$work/calls"'
check "one that cannot be read is named, and the rest still counted" \
  'grep -q "Not counted, see the log: o/gone" "$work/ci-minutes.md" && grep -q "::warning::o/gone" "$work/log"'
check "nothing counted is a failure, not an empty report" '[ "$(count o/gone)" != 0 ]'

issue() {   # issue ISSUES-JSON: the gh call that writes it
  printf '%s' "$1" > "$work/issues.json"; : > "$work/calls"
  ( cd "$work"; env PATH="$work/bin:$PATH" WORK="$work" GH_REPO=o/home TITLE="CI runner minutes" bash "$work/issue.sh" > "$work/log" 2>&1 )
  tail -1 "$work/calls"
}
check "the first report opens an issue" '[[ "$(issue "[]")" == "issue create --title CI runner minutes"* ]]'
check "the next one updates it" \
  '[[ "$(issue "[{\"number\":9,\"title\":\"CI runner minutes today\"},{\"number\":2,\"title\":\"CI runner minutes\",\"pull_request\":{}},{\"number\":4,\"title\":\"CI runner minutes\"}]")" == "issue edit 4 "* ]]'
exit $failed
