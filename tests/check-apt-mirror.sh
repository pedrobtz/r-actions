#!/usr/bin/env bash
# The step that keeps apt off a slow Ubuntu mirror, run as it is in
# r-cmd-check.yml against a stub curl that answers with a set speed per
# mirror. Also breaks the lint rule each way it can be broken: the step
# missing, after the first use of apt, and one copy changed.
#
# `check-apt-mirror.sh runner` is for a GitHub runner only: it lets the step
# rewrite the machine's real list, then checks where apt goes.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
azure=http://azure.archive.ubuntu.com/ubuntu/ ubuntu=https://archive.ubuntu.com/ubuntu/
failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }

python3 - "$root/.github/workflows/r-cmd-check.yml" "$work" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["runners"]["steps"]
run = next(s for s in steps if s.get("id") == "apt-mirror")["run"]
open(f"{sys.argv[2]}/real.sh", "w").write(run)
for path, stub in (("/etc/apt/apt-mirrors.txt", "mirrors"), ("/etc/os-release", "os-release")):
    assert path in run, f"the step no longer reads {path}"
    run = run.replace(path, f"{sys.argv[2]}/{stub}")
open(f"{sys.argv[2]}/step.sh", "w").write(run)
PY

mkdir -p "$work/bin"
if [ "${1:-}" = runner ]; then
  printf '#!/bin/sh\nfor url; do :; done\ncase "$url" in https://archive.*) echo 9000000 ;; *) echo 120000; exit 28 ;; esac\n' > "$work/bin/curl"
  chmod +x "$work/bin/curl"
  cat /etc/apt/apt-mirrors.txt
  PATH="$work/bin:$PATH" bash --noprofile --norc -eo pipefail "$work/real.sh"
  cat /etc/apt/apt-mirrors.txt
  sudo rm -rf /var/lib/apt/lists/*
  sudo apt-get update > "$work/log" 2>&1
  grep -E '^(Get|Hit|Ign|Err|Fetched)' "$work/log"
  check "apt takes the lists from the second mirror" 'grep -q "^Get:.* https://archive.ubuntu.com/ubuntu" "$work/log"'
  check "and nothing from the slow one" '! grep -qE "^(Get|Hit).*(azure|ec2)[.]" "$work/log"'
  exit "$failed"
fi
echo 'VERSION_CODENAME=resolute' > "$work/os-release"
# Answers as curl does: AZURE and UBUNTU are "SPEED EXIT-STATUS".
cat > "$work/bin/curl" <<'C'
#!/bin/sh
for url; do :; done
echo "$url" >> "$WORK/urls"
case "$url" in *azure*) set -- $AZURE ;; *) set -- $UBUNTU ;; esac
printf '%s' "$1"; exit "$2"
C
printf '#!/bin/sh\nexec "$@"\n' > "$work/bin/sudo"
chmod +x "$work/bin/curl" "$work/bin/sudo"

run() {   # run AZURE UBUNTU: the step's exit status in $status
  : > "$work/urls"; status=0
  WORK=$work AZURE=$1 UBUNTU=$2 PATH="$work/bin:$PATH" \
    bash --noprofile --norc -eo pipefail "$work/step.sh" > "$work/log" 2>&1 || status=$?
}
list() { printf '%s\tpriority:1\n%s\tpriority:2\nhttps://security.ubuntu.com/ubuntu/\tpriority:3\n' "$azure" "$ubuntu" > "$work/mirrors"; cp "$work/mirrors" "$work/before"; }
same() { [ "$status" -eq 0 ] && cmp -s "$work/mirrors" "$work/before"; }
switched() { [ "$status" -eq 0 ] && grep -q "^${azure}	priority:9$" "$work/mirrors" \
  && grep -q "^${ubuntu}	priority:2$" "$work/mirrors" && [ "$(wc -l < "$work/mirrors")" -eq 3 ]; }

list; run "12000000 0" "9000000 0"
check "a fast mirror is kept" same
check "and the second is not asked" '[ "$(wc -l < "$work/urls")" -eq 1 ]'
check "the file asked for is the release's own" 'grep -qx "${azure}dists/resolute/main/binary-amd64/Packages.gz" "$work/urls"'
list; run "120000 28" "9000000 0"
check "a slow mirror goes last, and stays in the list" switched
check "and the log says so, with both speeds" 'grep -q "^::notice::.*120 kB/s.*9000 kB/s" "$work/log"'
list; run "120000.531 28" "9000000.004 0"
check "speeds with decimals, as older curls print, are read" switched
list; run "0 22" "9000000 0"
check "a mirror that answers with an error goes last" switched
list; run "120000 28" "200000 28"
check "two slow mirrors: nothing changes" same
list; run "0 6" "0 6"
check "no network: nothing changes, and the step passes" same
printf '%s\tpriority:1\n' "$azure" > "$work/mirrors"; cp "$work/mirrors" "$work/before"; run "120000 28" "9000000 0"
check "a list with one mirror is left alone" same
rm "$work/mirrors"; run "120000 28" "9000000 0"
check "no mirror list: the step passes" '[ "$status" -eq 0 ] && [ ! -e "$work/mirrors" ]'

# --- the lint rule -----------------------------------------------------------
lint() {   # lint PYTHON: edits `steps`, valgrind.yml's, in a copy, and lints it
  rm -rf "$work/copy"; mkdir -p "$work/copy/.github"
  cp -R "$root/.github/workflows" "$work/copy/.github/"
  python3 - "$work/copy/.github/workflows/valgrind.yml" "$1" <<'PY'
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
steps = doc["jobs"]["valgrind"]["steps"]
at = next(i for i, s in enumerate(steps) if s.get("id") == "apt-mirror")
exec(sys.argv[2])
yaml.safe_dump(doc, open(sys.argv[1], "w"), sort_keys=False)
PY
  status=0; ( cd "$work/copy" && python3 "$root/tests/lint-workflows.py" ) > "$work/log" 2>&1 || status=$?
}
lint 'pass'
check "the workflows pass the linter" '[ "$status" -eq 0 ]'
lint 'del steps[at]'
check "a job without the step fails it" '[ "$status" -ne 0 ] && grep -q "valgrind.*uses apt before" "$work/log"'
lint 'steps.append(steps.pop(at))'
check "so does one that has it too late" '[ "$status" -ne 0 ] && grep -q "valgrind.*uses apt before" "$work/log"'
lint 'steps[at]["run"] += "true\n"'
check "and one changed copy" '[ "$status" -ne 0 ] && grep -q "keep every copy identical" "$work/log"'
exit "$failed"
