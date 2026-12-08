#!/usr/bin/env bash
# cran-accepted.yml's two steps, case by case: "Is the submitted version on
# CRAN?" against a fixture of CRAN's DESCRIPTION, and the close-out against a
# fake gh that applies the workflow's own --jq to canned JSON. Wrong, it
# merges a development bump before CRAN has accepted the version, files a
# second reminder or next-version issue every morning, or closes a version
# issue whose sub-issues are still open.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/cran/web/packages/pkg"

python3 - "$root/.github/workflows/cran-accepted.yml" "$work" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = {s.get("id"): s for s in wf["jobs"]["cran-accepted"]["steps"]}
open(f"{sys.argv[2]}/accepted.sh", "w").write(steps["accepted"]["run"])
open(f"{sys.argv[2]}/closeout.sh", "w").write(steps["closeout"]["run"])
PY

cat > "$work/cran/web/packages/pkg/DESCRIPTION" <<'EOF'
Package: pkg
Version: 0.1.2
Date/Publication: 2026-12-05 14:00:02 UTC
EOF

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

# --- Is the submitted version on CRAN? ---------------------------------------

accepted() {   # $1 case, $2 submitted version ("" for no record), $3 package
  local d="$work/a-$1"; mkdir -p "$d"; : > "$d/out"
  printf 'Package: %s\nVersion: 9.9.9\n' "${3:-pkg}" > "$d/DESCRIPTION"
  [ -z "$2" ] || printf 'Version: %s\nDate: 2026-12-01 10:00:00 UTC\nSHA: abc\n' "$2" > "$d/CRAN-SUBMISSION"
  ( cd "$d" && env GITHUB_OUTPUT="$d/out" FILE=CRAN-SUBMISSION CRAN_URL="file://$work/cran" \
      bash "$work/accepted.sh" > "$d/log" 2>&1 ) || echo "exit $?" >> "$d/log"
}
output() { sed -n "s/^$2=//p" "$work/a-$1/out"; }

accepted yes 0.1.2
[ "$(output yes accepted)/$(output yes version)/$(output yes published)" = true/0.1.2/2026-12-05 ] \
  && ok "the submitted version on CRAN is accepted" || bad "yes: $(cat "$work/a-yes/out" "$work/a-yes/log")"
accepted older 0.1.3
[ "$(output older accepted)" = false ] && grep -q '0.1.3 is not published yet' "$work/a-older/log" \
  && ok "CRAN still on the previous version is not accepted" || bad "older: $(cat "$work/a-older/log")"
accepted none ""
[ "$(output none accepted)" = false ] && ok "no CRAN-SUBMISSION is nothing to do" || bad "none: $(cat "$work/a-none/log")"
accepted new 0.1.0 newpkg
[ "$(output new accepted)" = false ] && ! grep -q '^exit' "$work/a-new/log" \
  && ok "a package CRAN has not published is not an error" || bad "new: $(cat "$work/a-new/log")"

# --- Close out the release ----------------------------------------------------

cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
kind="$1 $2"; expr=""; args=" $* "
while [ $# -gt 0 ]; do case "$1" in --jq) expr=$2; shift ;; esac; shift; done
fixture() { f="$GH_FIXTURES/$1.json"; [ -f "$f" ] || echo "$2" > "$f"; jq -r "$expr" "$f"; }
if [ "${kind%% *}" = api ]; then
  method=GET; path=""
  set -f; set -- $args; set +f
  shift
  while [ $# -gt 0 ]; do
    case "$1" in -X) method=$2; shift ;; -f|--jq) shift ;; -*) ;; *) [ -n "$path" ] || path=$1 ;; esac
    shift
  done
  [ "$method" = GET ] || exit 0
  case "$path" in
    */milestones*) fixture milestones '[]' ;;
    */issues/*) fixture "sub-${path##*/}" '{"sub_issues_summary":{"total":0,"completed":0}}' ;;
  esac
  exit 0
fi
case "$kind" in
  "pr list") fixture prs '[]' ;;
  "pr view") fixture prview '{"comments":[]}' ;;
  "pr merge") [ -z "${GH_MERGE_FAIL:-}" ] || { echo "GraphQL: Repository rule violations found" >&2; exit 1; } ;;
  "issue list")
    case "$args" in
      *" --label cran-release "*) fixture reminders '[]' ;;
      *" --label stage "*) fixture stage '[]' ;;
      *) fixture issues '[]' ;;
    esac ;;
  "issue create") echo "https://github.com/o/pkg/issues/77" ;;
esac
SH
chmod +x "$work/bin/gh"

closeout() {   # $1 case; fixtures as files written before the call
  local d="$work/c-$1"; mkdir -p "$d"; : > "$d/gh.log"
  env PATH="$work/bin:$PATH" GH_LOG="$d/gh.log" GH_FIXTURES="$d" GH_TOKEN=x REPO=o/pkg OWNER=owner \
    PKG=pkg VERSION=0.1.2 PUBLISHED=2026-12-05 MERGE=true CLOSE_ISSUE=true NEXT_VERSION=true \
    REMINDER=true DAYS=42 \
    ASSIGNEES="" RUN=https://run/1 RUNNER_TEMP="$d" GH_MERGE_FAIL="${FAIL:-}" \
    bash "$work/closeout.sh" > "$d/log" 2>&1 || echo "exit $?" >> "$d/log"
}
fix() { mkdir -p "$work/c-$1"; printf '%s' "$3" > "$work/c-$1/$2.json"; }
writes() {
  grep -E '^(pr|issue) |^api -X' "$work/c-$1/gh.log" | grep -vE '^(pr list|pr view|issue list)' \
    | cut -d' ' -f1-3 | tr '\n' ','
}
# The next version's issue and milestone as the day after a release sees them.
current() {
  fix "$1" stage '[{"number":77,"title":"v0.1.3","milestone":{"title":"v0.1.3"}}]'
  fix "$1" milestones '[{"number":2,"title":"v0.1.3","due_on":"2027-01-16T12:00:00Z"}]'
  fix "$1" reminders '[{"number":9,"title":"CRAN release reminder: open from 2027-01-16"}]'
}

fix full prs '[{"number":12}]'
fix full issues '[{"number":3,"title":"v0.1.2"},{"number":4,"title":"v0.1.20"}]'
fix full reminders '[{"number":5,"title":"CRAN release reminder: open from 2026-11-01"}]'
closeout full
[ "$(writes full)" = "pr merge 12,issue close 3,issue create --repo,api -X POST,issue edit 77,issue close 5,issue create --repo," ] \
  && ok "acceptance merges the bump, closes v0.1.2 only, opens the next version, and rotates the reminder" \
  || bad "full: [$(writes full)] $(cat "$work/c-full/log")"
grep -q -- '--title CRAN release reminder: open from 2027-01-16' "$work/c-full/gh.log" \
  && ok "the reminder is dated publication plus 42 days" || bad "reminder title: $(grep 'issue create' "$work/c-full/gh.log")"
grep -q -- '--subject Post-release: pkg 0.1.2 \[skip ci\]' "$work/c-full/gh.log" \
  && ok "the merge commit skips CI" || bad "subject: $(grep 'pr merge' "$work/c-full/gh.log")"
grep -q '| Open from | 2027-01-16 |' "$work/c-full/reminder.md" && ! grep -q '^ ' "$work/c-full/reminder.md" \
  && ok "the reminder body is a table, not indented code" || bad "reminder body: $(cat "$work/c-full/reminder.md")"

current done
closeout done
[ -z "$(writes done)" ] && grep -q 'reminder #9 is current' "$work/c-done/log" \
  && ok "the day after, nothing is written" || bad "done: [$(writes done)] $(cat "$work/c-done/log")"

fix blocked prs '[{"number":12}]'
current blocked
FAIL=1 closeout blocked
[ "$(writes blocked)" = "pr merge 12,pr merge 12,pr merge 12,pr comment 12," ] \
  && grep -q -- '--body <!-- r-actions:cran-accepted:0.1.2 -->' "$work/c-blocked/gh.log" \
  && grep -q '@owner CRAN published pkg 0.1.2' "$work/c-blocked/gh.log" \
  && ok "a merge a ruleset refuses becomes one @mention" || bad "blocked: [$(writes blocked)] $(cat "$work/c-blocked/log")"
fix said prs '[{"number":12}]'
fix said prview '{"comments":[{"body":"<!-- r-actions:cran-accepted:0.1.2 -->\n@owner ..."}]}'
current said
FAIL=1 closeout said
[ "$(writes said)" = "pr merge 12,pr merge 12,pr merge 12," ] && ok "and is not repeated the next day" \
  || bad "said: [$(writes said)]"

# --- The next version --------------------------------------------------------

grep -q -- '--label stage --title v0.1.3' "$work/c-full/gh.log" \
  && ok "with no planned version, v<patch bump> is opened, labelled stage" \
  || bad "next title: $(grep 'issue create' "$work/c-full/gh.log")"
grep -q -- 'title=v0.1.3 -f due_on=2027-01-16T12:00:00Z' "$work/c-full/gh.log" \
  && grep -q -- 'issue edit 77 --repo o/pkg --milestone v0.1.3' "$work/c-full/gh.log" \
  && ok "its milestone is due on publication plus 42 days, and holds it" \
  || bad "milestone: $(grep -E 'milestones|issue edit' "$work/c-full/gh.log")"
grep -q 'due on 2027-01-16' "$work/c-full/next-version.md" && ! grep -q '^ ' "$work/c-full/next-version.md" \
  && ok "the next version's body names the date" || bad "next body: $(cat "$work/c-full/next-version.md")"

current planned
fix planned stage '[{"number":3,"title":"v0.1.2","milestone":null},{"number":30,"title":"v0.3.0","milestone":null},{"number":20,"title":"v0.2.0","milestone":null},{"number":8,"title":"v0.1.1","milestone":null},{"number":6,"title":"v0.10","milestone":null}]'
fix planned milestones '[]'
closeout planned
[ "$(writes planned)" = "api -X POST,issue edit 20," ] \
  && grep -q -- 'title=v0.2.0 -f due_on=2027-01-16T12:00:00Z' "$work/c-planned/gh.log" \
  && ok "a planned version is kept: the lowest above the release, not 0.1.1 or the release itself" \
  || bad "planned: [$(writes planned)] $(cat "$work/c-planned/log")"

current moved
fix moved milestones '[{"number":2,"title":"v0.1.3","due_on":"2026-12-31T12:00:00Z"}]'
closeout moved
[ "$(writes moved)" = "api -X PATCH," ] && grep -q 'milestones/2 -f due_on=2027-01-16T12:00:00Z' "$work/c-moved/gh.log" \
  && ok "a milestone with another date is moved, not duplicated" || bad "moved: [$(writes moved)] $(cat "$work/c-moved/gh.log")"

current other
fix other stage '[{"number":77,"title":"v0.1.3","milestone":{"title":"Spring"}}]'
closeout other
[ -z "$(writes other)" ] && grep -q 'is in milestone Spring' "$work/c-other/log" \
  && ok "an issue in another milestone is left there, with a warning" || bad "other: [$(writes other)] $(cat "$work/c-other/log")"

current subs
fix subs issues '[{"number":3,"title":"v0.1.2"}]'
fix subs sub-3 '{"sub_issues_summary":{"total":3,"completed":2}}'
closeout subs
[ -z "$(writes subs)" ] && grep -q 'has 1 open sub-issue(s); left open' "$work/c-subs/log" \
  && ok "a version issue with open sub-issues is not closed" || bad "subs: [$(writes subs)] $(cat "$work/c-subs/log")"

exit "$failed"
