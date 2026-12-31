#!/usr/bin/env bash
# Turns lean pull requests on or off (README, "Lean pull requests"): the
# repository variable R_ACTIONS_PR_CI, and the `full-ci` label that asks for
# the full set.
#
# Dry run by default: it prints what it would change. --apply changes it, and
# running it again changes nothing more.
#
#   scripts/setup-pr-ci.sh OWNER/REPO [OWNER/REPO ...] [--off] [--apply]
#
# Needs gh, signed in with admin on the repositories. --off deletes the
# variable and leaves the label, which means the same without it.
set -euo pipefail

VARIABLE=R_ACTIONS_PR_CI
usage() { awk 'NR > 1 && /^#/ { sub(/^# ?/, ""); print; next } NR > 1 { exit }' "$0"; exit "${1:-2}"; }

apply=false off=false repos=()
for arg in "$@"; do
  case "$arg" in
    --apply) apply=true ;;
    --off) off=true ;;
    -h|--help) usage 0 ;;
    -*) echo "unknown option: $arg" >&2; usage ;;
    */*) repos+=("$arg") ;;
    *) echo "not OWNER/REPO: $arg" >&2; usage ;;
  esac
done
[ "${#repos[@]}" -gt 0 ] || usage

run() {
  if [ "$apply" = true ]; then "$@"; else echo "  would run: $*"; fi
}

for repo in "${repos[@]}"; do
  value=$(gh variable get "$VARIABLE" --repo "$repo" 2>/dev/null) || value=""
  echo "$repo: $VARIABLE is ${value:-not set}"
  if [ "$off" = true ]; then
    [ -z "$value" ] || run gh variable delete "$VARIABLE" --repo "$repo"
    continue
  fi
  [ "$value" = lean ] || run gh variable set "$VARIABLE" --repo "$repo" --body lean
  labels=$(gh label list --repo "$repo" --limit 500 --json name --jq '.[].name')
  grep -qxF full-ci <<<"$labels" ||
    run gh label create full-ci --repo "$repo" --color B60205 \
      --description "Run the full CI set on this pull request"
done
