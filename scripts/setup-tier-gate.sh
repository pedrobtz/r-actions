#!/usr/bin/env bash
# Sets a repository up for the settle timer and the tier gate (README, "The
# settle timer and the tier gate"):
#
#   * the `ci-settle` environment, with a wait timer, that a pull request's
#     further pushes wait in before their heavy jobs start;
#   * a ruleset named `tier-gate` on the default branch that requires the
#     `<caller job> / tier gate` check of every r-actions call that reports
#     one, with no bypass, so that `gh pr merge --admin` is refused too.
#
# Dry run by default: it prints what it would change. --apply changes it,
# and running it again updates rather than duplicates.
#
#   scripts/setup-tier-gate.sh OWNER/REPO [--ref REF] [--wait MINUTES]
#                              [--only environment|ruleset] [--apply]
#   scripts/setup-tier-gate.sh --contexts DIR     # print candidate checks
#
# --ref reads the callers on another branch, for a trial; the ruleset still
# applies to the default branch. Needs gh (signed in, admin on the
# repository), jq, and python3 with PyYAML.
#
# A check is required only where it is certain to report on every pull
# request: a caller workflow triggered by `pull_request` without a `paths`
# filter, a calling job with no `if:` of its own (a skipped calling job
# reports no `/ tier gate` check, and a required check that never reports
# blocks every merge), and an r-actions ref whose workflow has the
# `tier-gate` job. Anything left out is listed with the reason.
set -euo pipefail

PYTHON=${PYTHON:-python3}
ENVIRONMENT=ci-settle
RULESET=tier-gate
# The GitHub Actions app: the check must come from Actions, not from any
# app or status that happens to use the same name.
ACTIONS_APP=15368

usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit "${1:-2}"; }

# Candidate checks from a directory of caller workflows, one per line:
# context, caller file, r-actions workflow, ref; reasons on stderr.
contexts() {
  "$PYTHON" - "$1" "${2:-main}" <<'PY'
import fnmatch, pathlib, re, sys
import yaml

root, default = pathlib.Path(sys.argv[1]), sys.argv[2]
USES = re.compile(r"^pedrobtz/r-actions/\.github/workflows/([^@/]+\.yml)@(\S+)$")
seen = {}
for path in sorted(list(root.glob("*.yml")) + list(root.glob("*.yaml"))):
    try:
        doc = yaml.safe_load(path.read_text())
    except yaml.YAMLError as exc:
        print(f"skip {path.name}: does not parse ({exc})", file=sys.stderr)
        continue
    if not isinstance(doc, dict):
        continue
    on = doc.get("on", doc.get(True))
    if isinstance(on, str):
        on = {on: None}
    elif isinstance(on, list):
        on = {k: None for k in on}
    elif not isinstance(on, dict):
        on = {}
    if "pull_request" not in on:
        continue
    pr = on["pull_request"] or {}
    if "paths" in pr or "paths-ignore" in pr:
        print(f"skip {path.name}: its pull_request trigger has a paths filter, "
              f"so its checks do not report on every pull request", file=sys.stderr)
        continue
    branches, ignored = pr.get("branches"), pr.get("branches-ignore")
    if (branches and not any(fnmatch.fnmatchcase(default, b) for b in branches)) \
            or (ignored and any(fnmatch.fnmatchcase(default, b) for b in ignored)):
        print(f"skip {path.name}: it does not run on pull requests to {default}",
              file=sys.stderr)
        continue
    for job, body in (doc.get("jobs") or {}).items():
        if not isinstance(body, dict):
            continue
        m = USES.match(str(body.get("uses", "")))
        if not m:
            continue
        if "if" in body:
            print(f"skip {path.name} job {job}: it has an `if:` of its own, and "
                  f"a skipped calling job reports no tier gate", file=sys.stderr)
            continue
        name = str(body.get("name", job))
        if "${{" in name:
            print(f"skip {path.name} job {job}: its name is an expression",
                  file=sys.stderr)
            continue
        context = f"{name} / tier gate"
        if context in seen:
            print(f"skip {path.name} job {job}: `{context}` is also "
                  f"{seen[context]}'s", file=sys.stderr)
            continue
        seen[context] = path.name
        print(f"{context}\t{path.name}\t{m.group(1)}\t{m.group(2)}")
PY
}

repo="" ref="" wait=20 only="" apply=false
while [ $# -gt 0 ]; do
  case "$1" in
    --contexts) [ $# -ge 2 ] || usage; contexts "$2" "${3:-main}"; exit ;;
    --ref) ref=${2:?--ref needs a value}; shift ;;
    --wait) wait=${2:?--wait needs a value}; shift ;;
    --only) only=${2:?--only needs environment or ruleset}; shift ;;
    --apply) apply=true ;;
    -h|--help) usage 0 ;;
    -*) echo "unknown option $1" >&2; usage ;;
    *) [ -z "$repo" ] || usage; repo=$1 ;;
  esac
  shift
done
[ -n "$repo" ] || usage
case "$only" in ""|environment|ruleset) ;; *) usage ;; esac
[[ $wait =~ ^[0-9]+$ ]] && [ "$wait" -ge 1 ] && [ "$wait" -le 43200 ] ||
  { echo "--wait must be 1 to 43200 minutes" >&2; exit 2; }
"$PYTHON" -c 'import yaml' 2>/dev/null ||
  { echo "$PYTHON has no PyYAML (python3 -m venv /tmp/ra && /tmp/ra/bin/pip install pyyaml; PYTHON=/tmp/ra/bin/python3)" >&2; exit 2; }

work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
info=$(gh api "repos/$repo" --jq '[.default_branch, .private] | @tsv')
default=$(cut -f1 <<<"$info") private=$(cut -f2 <<<"$info")
ref=${ref:-$default}
run() { if [ "$apply" = true ]; then "$@"; else echo "  would run: $*"; fi; }
echo "$repo: default branch $default, private $private; callers read at $ref; $([ "$apply" = true ] && echo applying || echo 'dry run, --apply to change')"

if [ "$only" != ruleset ]; then
  echo
  echo "Environment $ENVIRONMENT: wait timer $wait minutes"
  if [ "$private" = true ]; then
    echo "  note: a wait timer on a private repository needs GitHub Enterprise; GitHub may refuse it" >&2
  fi
  now=$(gh api "repos/$repo/environments/$ENVIRONMENT" \
          --jq '[.protection_rules[]? | select(.type == "wait_timer") | .wait_timer][0] // "none"' 2>/dev/null) ||
    now="absent"
  echo "  now: $now"
  if [ "$now" = "$wait" ]; then
    echo "  already set"
  else
    # No branch policy: pull requests wait whatever their branch.
    jq -n --argjson w "$wait" '{wait_timer: $w, deployment_branch_policy: null}' > "$work/environment.json"
    run gh api -X PUT "repos/$repo/environments/$ENVIRONMENT" --input "$work/environment.json" --silent
  fi
fi

[ "$only" = environment ] && exit 0

echo
echo "Ruleset $RULESET: required checks from the callers at $ref"
gh api "repos/$repo/contents/.github/workflows?ref=$ref" \
  --jq '.[] | select(.type == "file") | select(.name | test("\\.ya?ml$")) | .name' |
while IFS= read -r f; do
  gh api "repos/$repo/contents/.github/workflows/$f?ref=$ref" --jq .content | base64 --decode > "$work/$f"
done
contexts "$work" "$default" > "$work/candidates.tsv"

# Only the r-actions refs whose workflow carries the tier gate report it.
: > "$work/required.tsv"
while IFS=$'\t' read -r context file wf at; do
  key="$wf@$at"
  if [ ! -e "$work/has-$key" ]; then
    if gh api "repos/pedrobtz/r-actions/contents/.github/workflows/$wf?ref=$at" --jq .content 2>/dev/null |
         base64 --decode 2>/dev/null | grep -q '^  tier-gate:$'; then
      echo yes > "$work/has-$key"
    else
      echo no > "$work/has-$key"
    fi
  fi
  if [ "$(cat "$work/has-$key")" = yes ]; then
    printf '%s\n' "$context" >> "$work/required.tsv"
    echo "  require: $context ($file, $wf@$at)"
  else
    echo "  skip $file: $wf@$at has no tier gate" >&2
  fi
done < "$work/candidates.tsv"

existing=$(gh api "repos/$repo/rulesets" --jq ".[] | select(.name == \"$RULESET\") | .id" 2>/dev/null || true)
if [ ! -s "$work/required.tsv" ]; then
  echo "  no check reports a tier gate at $ref: nothing to require"
  if [ -n "$existing" ]; then
    echo "  the existing ruleset $existing is left as it is"
  fi
  exit 0
fi
jq -Rn --argjson app "$ACTIONS_APP" --arg name "$RULESET" '{
  name: $name, target: "branch", enforcement: "active", bypass_actors: [],
  conditions: {ref_name: {include: ["~DEFAULT_BRANCH"], exclude: []}},
  rules: [{type: "required_status_checks", parameters: {
    strict_required_status_checks_policy: false,
    do_not_enforce_on_create: false,
    required_status_checks: [inputs | {context: ., integration_id: $app}]}}]
}' < "$work/required.tsv" > "$work/ruleset.json"
if [ -n "$existing" ]; then
  echo "  update ruleset $existing"
  run gh api -X PUT "repos/$repo/rulesets/$existing" --input "$work/ruleset.json" --silent
else
  echo "  create the ruleset"
  run gh api -X POST "repos/$repo/rulesets" --input "$work/ruleset.json" --silent
fi
if [ "$apply" = true ]; then
  echo "Done. To turn it off: gh api -X DELETE repos/$repo/rulesets/\$(gh api repos/$repo/rulesets --jq '.[] | select(.name == \"$RULESET\") | .id')"
fi
