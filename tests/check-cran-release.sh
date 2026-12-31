#!/usr/bin/env bash
# cran-release.yml's record step reads CRAN-SUBMISSION as DCF, whatever
# line the SHA lands on. Its tag step and the step that reports a refused tag, case
# by case, against a local remote. GitHub refuses the workflow token a tag
# on a commit whose workflow files differ from the default branch (imf.data
# 0.3.0, December 2026); a pre-receive hook here answers with GitHub's own
# wording. A refused tag must not fail the step -- the bump still opens --
# and must leave the maintainer the exact commands; any other refusal must
# still fail it.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/cran-release.yml" "$work" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = wf["jobs"]["release"]["steps"]
record = next(s for s in steps if s.get("id") == "record")
open(f"{sys.argv[2]}/record.sh", "w").write(record["run"])
tag = next(s for s in steps if s.get("id") == "tag")
open(f"{sys.argv[2]}/tag.sh", "w").write(tag["run"])
bump = next(s for s in steps if s.get("id") == "bump")
open(f"{sys.argv[2]}/bump.sh", "w").write(bump["run"])
cond = wf["jobs"]["release"]["if"]
assert cond == ("github.event_name != 'push' || github.ref == "
                "format('refs/heads/{0}', github.event.repository.default_branch)"), \
    f"a push to a branch other than the default can release: {cond}"
print("ok   only the default branch releases on a push")
report = next(s for s in steps if s.get("name") == "Report a tag left to the maintainer")
open(f"{sys.argv[2]}/report.sh", "w").write(report["run"])
PY

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

git_q() { git -c init.defaultBranch=main -c user.name=t -c user.email=t@t "$@"; }

# A remote with two commits; `hook` decides what its pre-receive does.
setup() {   # $1: case name, $2: hook body
  local d="$work/$1"
  git_q init -q --bare "$d/remote.git"
  printf '#!/bin/sh\n%s\n' "$2" > "$d/remote.git/hooks/pre-receive"
  chmod +x "$d/remote.git/hooks/pre-receive"
  git_q init -q "$d/seed"
  ( cd "$d/seed" && echo 1 > f && git_q add f && git_q commit -qm one &&
    echo 2 > f && git_q commit -qam two &&
    mv "$d/remote.git/hooks/pre-receive" "$d/hook" &&
    git_q push -q "$d/remote.git" main && mv "$d/hook" "$d/remote.git/hooks/pre-receive" )
  git_q clone -q "$d/remote.git" "$d/clone"
  echo "$d"
}
run_tag() {   # $1: case dir, $2: sha; sets rc
  : > "$1/out"
  set +e
  ( cd "$1/clone" && env GITHUB_OUTPUT="$1/out" PKG=pkg VERSION=0.3.0 SHA="$2" \
      CALLER=cran-release.yaml BASE=main REPO=o/pkg bash "$work/tag.sh" > "$1/log" 2>&1 )
  rc=$?
  set -e
}
output() { sed -n "s/^$2=//p" "$1/out"; }
remote_tag() { git --git-dir="$1/remote.git" rev-list -n1 refs/tags/0.3.0 2>/dev/null || true; }
sha_of() { git --git-dir="$1/remote.git" rev-parse "$2"; }

refuse='echo "refusing to allow a GitHub App to create or update workflow \`.github/workflows/x.yml\` without \`workflows\` permission" >&2; exit 1'

# 1. Accepted: tagged, on the submitted commit.
d=$(setup accepted 'exit 0'); s=$(sha_of "$d" main~1); run_tag "$d" "$s"
[ "$rc" = 0 ] && [ "$(output "$d" tagged)" = true ] && [ "$(remote_tag "$d")" = "$s" ] \
  && ok "an accepted push tags the submitted commit" || bad "accepted: rc=$rc $(cat "$d/out") tag=$(remote_tag "$d")"

# 2. Refused for workflows permission: the step passes, nothing is tagged,
#    and the commands push the tag without --force.
d=$(setup refused "$refuse"); s=$(sha_of "$d" main~1); run_tag "$d" "$s"
fix=$(sed -n '/^fix<<EOF_FIX$/,/^EOF_FIX$/p' "$d/out")
[ "$rc" = 0 ] && [ "$(output "$d" tagged)" = false ] && [ -z "$(remote_tag "$d")" ] \
  && ok "a workflows-permission refusal passes the step, untagged" || bad "refused: rc=$rc $(cat "$d/log")"
grep -qx "git push origin refs/tags/0.3.0" <<<"$fix" \
  && grep -qx "git tag -f -a 0.3.0 $s -m \"pkg 0.3.0\"" <<<"$fix" \
  && grep -q '^gh workflow run "cran-release.yaml" --repo o/pkg --ref main' <<<"$fix" \
  && ok "the commands tag the submitted commit and rerun the caller" || bad "refused fix: [$fix]"

# 3. Refused for any other reason: the step fails.
d=$(setup other 'echo "pre-receive hook declined: disk full" >&2; exit 1'); s=$(sha_of "$d" main~1); run_tag "$d" "$s"
[ "$rc" != 0 ] && [ -z "$(output "$d" tagged)" ] \
  && ok "any other refusal fails the step" || bad "other: rc=$rc $(cat "$d/out")"

# 4. A resubmission refused: the commands move the tag with --force.
d=$(setup resubmission 'exit 0'); old=$(sha_of "$d" main); s=$(sha_of "$d" main~1)
git_q -C "$d/clone" tag -a 0.3.0 "$old" -m old; git_q -C "$d/clone" push -q origin refs/tags/0.3.0
printf '#!/bin/sh\n%s\n' "$refuse" > "$d/remote.git/hooks/pre-receive"
run_tag "$d" "$s"
fix=$(sed -n '/^fix<<EOF_FIX$/,/^EOF_FIX$/p' "$d/out")
[ "$rc" = 0 ] && [ "$(output "$d" tagged)" = false ] && [ "$(remote_tag "$d")" = "$old" ] \
  && grep -qx "git push --force origin refs/tags/0.3.0" <<<"$fix" \
  && ok "a refused resubmission leaves the old tag and says --force" || bad "resubmission: rc=$rc [$fix]"

# 5. Already tagged there: nothing pushed (the hook would refuse), tagged.
d=$(setup already 'exit 0'); s=$(sha_of "$d" main~1)
git_q -C "$d/clone" tag -a 0.3.0 "$s" -m pkg; git_q -C "$d/clone" push -q origin refs/tags/0.3.0
printf '#!/bin/sh\n%s\n' "$refuse" > "$d/remote.git/hooks/pre-receive"
run_tag "$d" "$s"
[ "$rc" = 0 ] && [ "$(output "$d" tagged)" = true ] \
  && ok "a tag already on the submitted commit is left alone" || bad "already: rc=$rc $(cat "$d/log")"

# 6. The report step fails the job and puts the commands in the summary.
set +e
env VERSION=0.3.0 FIX=$'git push origin refs/tags/0.3.0\ngh workflow run x' \
  GITHUB_STEP_SUMMARY="$work/summary" bash "$work/report.sh" > "$work/report.log" 2>&1
rc=$?; set -e
[ "$rc" = 1 ] && grep -q '^::error::0.3.0 is not tagged' "$work/report.log" \
  && grep -qx 'git push origin refs/tags/0.3.0' "$work/summary" \
  && ok "the report step fails with the commands" || bad "report: rc=$rc $(cat "$work/report.log")"


# 7. The record step reads each layout write.dcf() produces: the SHA on its
# own line, on a continuation line (a narrow console, zufft 0.2.0), and
# either with CRLF line ends.
r="$work/record"; git_q init -q "$r"
( cd "$r" && printf 'Package: pkg\nVersion: 0.3.0\n' > DESCRIPTION &&
  git_q add DESCRIPTION && git_q commit -qm one )
full=$(git -C "$r" rev-parse HEAD)
record_case() {   # $1: label, $2: CRAN-SUBMISSION contents
  printf '%s' "$2" > "$r/CRAN-SUBMISSION"; : > "$r/out"
  set +e
  ( cd "$r" && env FILE=CRAN-SUBMISSION GITHUB_OUTPUT="$r/out" bash "$work/record.sh" > "$r/log" 2>&1 )
  rc=$?; set -e
  [ "$rc" = 0 ] && [ "$(output "$r" sha)" = "$full" ] && [ "$(output "$r" version)" = 0.3.0 ] \
    && [ "$(output "$r" date)" = "2026-12-09 09:47:43 UTC" ] \
    && ok "record: $1" || bad "record $1: rc=$rc $(cat "$r/log") $(cat "$r/out")"
}
record_case "SHA on its line" \
  $'Version: 0.3.0\nDate: 2026-12-09 09:47:43 UTC\nSHA: '"$full"$'\n'
record_case "SHA on a continuation line" \
  $'Version: 0.3.0\nDate: 2026-12-09 09:47:43 UTC\nSHA:\n    '"$full"$'\n'
record_case "continuation line, CRLF" \
  $'Version: 0.3.0\r\nDate: 2026-12-09 09:47:43 UTC\r\nSHA:\r\n    '"$full"$'\r\n'
record_case "abbreviated SHA, no final newline" \
  $'Version: 0.3.0\nDate: 2026-12-09 09:47:43 UTC\nSHA: '"${full:0:7}"
printf 'Version: 0.3.0\nSHA:\n' > "$r/CRAN-SUBMISSION"
set +e; ( cd "$r" && env FILE=CRAN-SUBMISSION GITHUB_OUTPUT="$r/out" bash "$work/record.sh" > "$r/log" 2>&1 ); rc=$?; set -e
[ "$rc" = 1 ] && grep -q 'needs both a Version: and a SHA: line' "$r/log" \
  && ok "record: an empty SHA still fails" || bad "record empty: rc=$rc $(cat "$r/log")"

# 8. The bump rebuilds its branch by force, so a branch that holds a person's
# commits is left alone (zumime#167 lost its own that way).
mkdir -p "$work/bin"; printf '#!/bin/sh\nexit 0\n' > "$work/bin/gh"; chmod +x "$work/bin/gh"
bot='41898282+github-actions[bot]@users.noreply.github.com'
bump_case() {   # $1: case name, $2: author of the commit already on the branch, or ''
  b="$work/$1"; git_q init -q --bare "$b/remote.git"; git_q clone -q "$b/remote.git" "$b/clone" 2>/dev/null
  ( cd "$b/clone" && git_q checkout -q -B main && printf 'Package: pkg\nVersion: 0.3.0\n' > DESCRIPTION &&
    git_q add . && git_q commit -qm one && git_q push -q origin main
    if [ -n "$2" ]; then
      git_q checkout -q -b post-release-0.3.0 && echo x > theirs && git_q add . &&
        git -c user.name=x -c user.email="$2" commit -qm theirs && git_q push -q origin post-release-0.3.0 &&
        git_q checkout -q main && git_q branch -qD post-release-0.3.0
    fi )
  before=$(git --git-dir="$b/remote.git" rev-parse -q --verify post-release-0.3.0 || true)
  set +e
  ( cd "$b/clone" && env PATH="$work/bin:$PATH" PKG=pkg VERSION=0.3.0 BASE=main REPO=o/pkg \
      RUNNER_TEMP="$b" bash "$work/bump.sh" > "$b/log" 2>&1 ); rc=$?; set -e
  after=$(git --git-dir="$b/remote.git" rev-parse -q --verify post-release-0.3.0 || true)
  version=$(git --git-dir="$b/remote.git" show post-release-0.3.0:DESCRIPTION 2>/dev/null | sed -n 's/^Version: //p')
}
bump_case bump-new ''
[ "$rc" = 0 ] && [ "$version" = 0.3.0.9000 ] && ok "bump: a new branch gets the development version" || bad "bump new: rc=$rc $(cat "$b/log")"
bump_case bump-bot "$bot"
[ "$rc" = 0 ] && [ "$version" = 0.3.0.9000 ] && [ "$before" != "$after" ] \
  && ok "bump: its own branch is rebuilt" || bad "bump bot: rc=$rc $(cat "$b/log")"
bump_case bump-person someone@example.org
[ "$rc" = 0 ] && [ "$before" = "$after" ] && grep -q '::warning::post-release-0.3.0 has commits' "$b/log" \
  && ok "bump: a person's branch is left alone, with a warning" || bad "bump person: rc=$rc $(cat "$b/log")"

exit $failed
