#!/usr/bin/env bash
# cran-checks.yml's two steps, case by case: "Read CRAN's results" against
# fixtures in CRAN's own layout, and the issue logic against a fake gh. A
# wrong answer from either fails nothing visibly: a fingerprint that moves
# from day to day comments on the issue every morning, and a missed NOTE is
# a deadline nobody hears about. The fixtures are built here with R, in the
# columns tools::CRAN_check_results() and friends return.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin" "$work/web/checks" "$work/web/packages/archpkg"

python3 - "$root/.github/workflows/cran-checks.yml" "$work" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = {s.get("id"): s for s in wf["jobs"]["cran-checks"]["steps"]}
open(f"{sys.argv[2]}/evaluate.R", "w").write(steps["evaluate"]["run"])
open(f"{sys.argv[2]}/issue.sh", "w").write(steps["issue"]["run"])
PY

Rscript - "$work/web" <<'R'
web <- commandArgs(TRUE)[1]
lv <- c("OK", "NOTE", "WARNING", "ERROR", "FAILURE")
fl <- c("r-devel-linux-x86_64-debian-gcc", "r-oldrel-macos-arm64", "r-oldrel-windows-x86_64")
pk <- c("okpkg", "notepkg", "issuepkg", "deadpkg", "otherpkg")
st <- list(
  okpkg = c("OK", "OK", "OK"), notepkg = c("OK", "NOTE", "NOTE"),
  issuepkg = c("OK", "OK", "OK"), deadpkg = c("ERROR", "OK", "OK"),
  otherpkg = c("WARNING", "WARNING", "WARNING")
)
res <- do.call(rbind, lapply(pk, function(p) data.frame(
  Flavor = fl, Package = p, Version = "0.1.0", Priority = NA_character_,
  Maintainer = "M <m@example.org>", Status = factor(st[[p]], lv, ordered = TRUE),
  Flags = "", T_install = 1, T_check = 2, T_total = 3, stringsAsFactors = FALSE)))
saveRDS(res, file.path(web, "checks/check_results.rds"))
bad <- res[res$Status != "OK", ]
det <- data.frame(
  Package = bad$Package, Version = bad$Version, Flavor = bad$Flavor,
  Check = ifelse(bad$Package == "deadpkg", "tests", "compiled code"),
  Status = bad$Status,
  Output = ifelse(bad$Package == "deadpkg", "Running 'testthat.R'\n  Error: boom | pipe",
                  "Found non-API calls to R: 'R_GetConnection'"),
  Flags = "", Maintainer = bad$Maintainer, stringsAsFactors = FALSE)
class(det) <- c("CRAN_check_details", "check_details", "data.frame")
saveRDS(det, file.path(web, "checks/check_details.rds"))
saveRDS(data.frame(Package = "issuepkg", Version = "0.1.0", kind = "valgrind",
                   href = "https://www.stats.ox.ac.uk/pub/bdr/memtests/valgrind/issuepkg",
                   stringsAsFactors = FALSE),
        file.path(web, "checks/check_issues.rds"))
db <- cbind(Package = pk, Version = "0.1.0",
            Deadline = ifelse(pk == "deadpkg", "2026-12-20", NA))
saveRDS(db, file.path(web, "packages/packages.rds"))
R
# Trimmed from CRAN's page for an archived package (A3, December 2026).
cat > "$work/web/packages/archpkg/index.html" <<'HTML'
<body>
<div class="container">
<p>Package &lsquo;archpkg&rsquo; was removed from the CRAN repository.</p>
<p>
Formerly available versions can be obtained from the
<a href="https://CRAN.R-project.org/src/contrib/Archive/archpkg"><span class="CRAN">archive</span></a>.
</p>
<p>
Archived on 2026-11-30 as issues were not corrected in time.
</p>
</div>
</body>
HTML

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

# --- Read CRAN's results ----------------------------------------------------

evaluate() {   # $1 case name, $2 package ("" reads DESCRIPTION), $3 severity
  local d="$work/$1"; mkdir -p "$d"; : > "$d/out"
  ( cd "$d" && env GITHUB_OUTPUT="$d/out" R_CRAN_WEB="${WEB:-file://$work}" \
      PACKAGE="$2" SEVERITY="${3:-NOTE}" BODY="$d/body.md" RUN="${RUNURL:-https://run/1}" \
      Rscript "$work/evaluate.R" > "$d/log" 2>&1 ) || echo "exit $?" >> "$d/log"
}
output() { sed -n "s/^$2=//p" "$work/$1/out"; }

evaluate ok okpkg
[ "$(output ok state)" = ok ] && ok "all OK is ok" || bad "okpkg state: $(output ok state) $(cat "$work/ok/log")"
[ "$(output ok summary)" = "okpkg 0.1.0: OK on 3 of 3 flavours." ] && ok "the summary counts flavours" \
  || bad "okpkg summary: [$(output ok summary)]"

evaluate note notepkg
[ "$(output note state)" = problem ] && ok "a NOTE is a problem" || bad "notepkg state: $(output note state)"
[ "$(output note summary)" = "notepkg 0.1.0: 2 NOTE" ] && ok "the summary counts NOTEs" \
  || bad "notepkg summary: [$(output note summary)]"
grep -q '| r-oldrel-macos-arm64 | 0.1.0 | NOTE |' "$work/note/body.md" && ok "the body tables the flavours" \
  || bad "notepkg table missing"
grep -q "R_GetConnection" "$work/note/body.md" && ok "the body carries CRAN's output" || bad "notepkg output missing"
grep -q '<!-- r-actions:cran-checks:notepkg -->' "$work/note/body.md" && ok "the body carries the marker" \
  || bad "marker missing"
fp=$(output note fingerprint)
RUNURL=https://run/2 evaluate note2 notepkg
[ -n "$fp" ] && [ "$(output note2 fingerprint)" = "$fp" ] && ok "the fingerprint does not change with the run" \
  || bad "fingerprint moved: [$fp] [$(output note2 fingerprint)]"

evaluate warnonly notepkg WARNING
[ "$(output warnonly state)" = ok ] && ok "min-severity WARNING ignores NOTEs" || bad "WARNING threshold: $(output warnonly state)"

evaluate issue issuepkg
[ "$(output issue state)" = problem ] && ok "an additional issue is a problem with every flavour OK" \
  || bad "issuepkg state: $(output issue state)"
[ "$(output issue summary)" = "issuepkg 0.1.0: additional: valgrind" ] && ok "the summary names the additional check" \
  || bad "issuepkg summary: [$(output issue summary)]"
evaluate issuew issuepkg ERROR
[ "$(output issuew state)" = problem ] && ok "an additional issue counts whatever min-severity" \
  || bad "issuepkg at ERROR: $(output issuew state)"

evaluate dead deadpkg
[ "$(output dead summary)" = "deadpkg 0.1.0: fix by 2026-12-20; 1 ERROR" ] && ok "a deadline leads the summary" \
  || bad "deadpkg summary: [$(output dead summary)]"
grep -q 'CRAN asks for a fix by 2026-12-20' "$work/dead/body.md" && ok "the body states the deadline" \
  || bad "deadline missing from the body"

evaluate arch archpkg
[ "$(output arch state)/$(output arch fingerprint)" = problem/archived ] && ok "an archived package is a problem" \
  || bad "archpkg: $(output arch state) $(output arch fingerprint) $(cat "$work/arch/log")"
grep -q '^Archived on 2026-11-30 as issues' "$work/arch/body.md" && grep -q "Package 'archpkg' was removed" "$work/arch/body.md" \
  && ok "the body quotes CRAN's notice and reason" || bad "archive text: $(cat "$work/arch/body.md")"

evaluate absent newpkg
[ "$(output absent state)" = absent ] && ok "a package not on CRAN is absent" || bad "newpkg: $(output absent state)"

mkdir -p "$work/desc"; printf 'Package: okpkg\nVersion: 0.1.0\n' > "$work/desc/DESCRIPTION"
evaluate desc ""
[ "$(output desc package)/$(output desc state)" = okpkg/ok ] && ok "the package defaults to DESCRIPTION" \
  || bad "DESCRIPTION default: $(output desc package) $(cat "$work/desc/log")"

WEB="file://$work/nowhere" evaluate down okpkg
[ "$(output down state)" = unknown ] && ! grep -q '^exit' "$work/down/log" && ok "a CRAN outage is unknown and exits 0" \
  || bad "outage: $(output down state) $(cat "$work/down/log")"

# --- Open, update or close the issue ----------------------------------------

# A fake gh: logs every call, and answers `issue list` from canned JSON
# through jq, so the --jq expression itself is exercised.
cat > "$work/bin/gh" <<'SH'
#!/usr/bin/env bash
echo "$*" >> "$GH_LOG"
if [ "$1 $2" = "issue list" ]; then
  state=""; expr=""
  while [ $# -gt 0 ]; do
    case "$1" in --state) state=$2; shift ;; --jq) expr=$2; shift ;; esac; shift
  done
  file="$GH_FIXTURES/$state.json"; [ -f "$file" ] || echo '[]' > "$file"
  jq -r "$expr" "$file"
fi
if [ "$1 $2" = "issue create" ]; then echo "https://github.com/o/r/issues/42"; fi
SH
chmod +x "$work/bin/gh"

issue_body() {   # $1 package, $2 fingerprint
  printf '<!-- r-actions:cran-checks:%s -->\\n<!-- r-actions:cran-checks:fingerprint:%s -->\\n## old' "$1" "$2"
}
run_issue() {   # $1 case, $2 state, $3 fingerprint, $4 open JSON, $5 closed JSON, $6 mode
  local d="$work/i-$1"; mkdir -p "$d"
  printf '%s' "${4:-[]}" > "$d/open.json"; printf '%s' "${5:-[]}" > "$d/closed.json"
  echo "## body" > "$d/body.md"; : > "$d/gh.log"
  env PATH="$work/bin:$PATH" GH_LOG="$d/gh.log" GH_FIXTURES="$d" GH_TOKEN=x REPO=o/r \
    LABEL=cran-alert MODE="${6:-issue}" OWNER=owner ASSIGNEES="${ASSIGN:-}" STATE="$2" PACKAGE=notepkg VERSION=0.1.0 \
    FINGERPRINT="$3" SUMMARY="notepkg 0.1.0: 2 NOTE" BODY="$d/body.md" RUN=https://run/9 \
    GITHUB_STEP_SUMMARY="$d/summary" bash "$work/issue.sh" > "$d/log" 2>&1 || echo "exit $?" >> "$d/log"
}
calls() { grep -v '^issue list' "$work/i-$1/gh.log" | cut -d' ' -f1-2 | tr '\n' ',' ; }

run_issue new problem aaa
[ "$(calls new)" = "label create,issue create,issue edit," ] && ok "a new problem opens an issue" || bad "new: [$(calls new)] $(cat "$work/i-new/log")"
grep -q '^issue edit 42 --repo o/r --add-assignee owner' "$work/i-new/gh.log" && ok "the new issue is assigned to the owner" \
  || bad "assignment: $(cat "$work/i-new/gh.log")"

same="[{\"number\":7,\"stateReason\":null,\"body\":\"$(issue_body notepkg aaa)\"}]"
run_issue same problem aaa "$same"
[ -z "$(calls same)" ] && grep -q '#7 already reports' "$work/i-same/log" && ok "the same findings leave the issue alone" \
  || bad "same: [$(calls same)] $(cat "$work/i-same/log")"

run_issue changed problem bbb "$same"
[ "$(calls changed)" = "issue edit,issue comment,issue edit," ] && ok "changed findings edit the body and comment" \
  || bad "changed: [$(calls changed)] $(cat "$work/i-changed/log")"
grep -q '^issue comment 7 .*--body @owner The findings changed' "$work/i-changed/gh.log" && ok "the change comment mentions the owner" \
  || bad "mention: $(grep comment "$work/i-changed/gh.log")"

other="[{\"number\":8,\"stateReason\":null,\"body\":\"$(issue_body otherpkg aaa)\"}]"
run_issue other problem aaa "$other"
[ "$(calls other)" = "label create,issue create,issue edit," ] && ok "another package's issue is not this one" \
  || bad "other: [$(calls other)]"

run_issue fixed ok "" "$same"
[ "$(calls fixed)" = "issue close," ] && ok "all OK closes the open issue" || bad "fixed: [$(calls fixed)] $(cat "$work/i-fixed/log")"

run_issue quiet ok ""
[ -z "$(calls quiet)" ] && ok "all OK with no issue does nothing" || bad "quiet: [$(calls quiet)]"

np="[{\"number\":5,\"stateReason\":\"NOT_PLANNED\",\"body\":\"$(issue_body notepkg aaa)\"}]"
run_issue silenced problem aaa "" "$np"
[ -z "$(calls silenced)" ] && ok "closed as not planned silences the same findings" || bad "silenced: [$(calls silenced)]"
run_issue reopened problem bbb "" "$np"
[ "$(calls reopened)" = "issue reopen,issue edit,issue comment,issue edit," ] && ok "new findings after not planned reopen the issue" \
  || bad "reopened: [$(calls reopened)]"

done_="[{\"number\":6,\"stateReason\":\"COMPLETED\",\"body\":\"$(issue_body notepkg aaa)\"}]"
run_issue back problem aaa "" "$done_"
[ "$(calls back)" = "issue reopen,issue edit,issue comment,issue edit," ] && grep -q '^issue reopen 6 ' "$work/i-back/gh.log" \
  && ok "closed as completed while still failing reopens, not duplicates" || bad "back: [$(calls back)]"

ASSIGN=none run_issue nobody problem aaa
[ "$(calls nobody)" = "label create,issue create," ] && ok "assignees none assigns nobody" || bad "nobody: [$(calls nobody)]"
ASSIGN="ann, bob" run_issue two problem bbb "$same"
grep -q -- '--add-assignee ann,bob' "$work/i-two/gh.log" && grep -q -- '--body @ann @bob The findings' "$work/i-two/gh.log" \
  && ok "listed assignees are assigned and mentioned" || bad "two: $(cat "$work/i-two/gh.log")"

run_issue unknown unknown ""
[ ! -s "$work/i-unknown/gh.log" ] && ok "an outage calls nothing" || bad "unknown: $(cat "$work/i-unknown/gh.log")"
run_issue summary problem aaa "" "" summary
[ ! -s "$work/i-summary/gh.log" ] && grep -q '## body' "$work/i-summary/summary" && ok "summary mode only writes the summary" \
  || bad "summary mode: $(cat "$work/i-summary/gh.log")"

exit "$failed"
