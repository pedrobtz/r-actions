#!/usr/bin/env bash
# exchange.yml's two scripts, on stand-in legs. The jobs exist to compare
# every leg with every other, so what must never be green is a leg that wrote
# nothing or did not arrive; and what one leg wrote must reach the package's
# script by name, for the log to say whose file was wrong.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/exchange.yml" "$work" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
for job in ("write", "check"):
    step = next(s for s in wf["jobs"][job]["steps"] if s.get("id") == job)
    assert "${{" not in step["run"], f"{job}: the script interpolates an expression"
    open(f"{sys.argv[2]}/{job}.sh", "w").write(step["run"])
w, c = wf["jobs"]["write"], wf["jobs"]["check"]
assert w["strategy"]["matrix"] == c["strategy"]["matrix"], "the two jobs run different legs"
assert set(c["needs"]) == {"changes", "write"}, "check does not wait for write"
up = next(s for s in w["steps"] if "upload-artifact" in str(s.get("uses")))["with"]
leg = "exchange-${{ matrix.leg.os }}-${{ matrix.leg.r }}"
env = next(s for s in w["steps"] if s.get("id") == "write")["env"]
assert up["name"] == leg == env["LEG"] and up["path"].endswith("r-actions-exchange/" + leg), \
    "what is written, uploaded and looked for have different names"
print("ok   wiring")
PY

# Rscript, standing in for the package: `write` leaves a file unless told not
# to, `check` fails on a directory holding a file called bad.
mkdir -p "$work/bin"
cat > "$work/bin/Rscript" <<'SH2'
#!/bin/sh
shift
mode=$1; shift
echo "$mode $*" >> calls
case "$mode" in
  write) [ -n "${WRITE_NOTHING:-}" ] || echo x > "$1/file" ;;
  check) for d in "$@"; do [ ! -e "$d/bad" ] || { echo "bad file in $d"; exit 3; }; done ;;
esac
SH2
chmod +x "$work/bin/Rscript"

failed=0
LEGS='[{"os": "ubuntu-latest", "r": "release"},
       {"os": "ubuntu-latest", "r": "4.1"},
       {"os": "windows-latest", "r": "release"}]'
# run <case> <write|check> <want exit> <text wanted in the output or calls>
run() {
  local d="$work/$1" rc=0
  # As GitHub runs `shell: bash`.
  (cd "$d" && PATH="$work/bin:$PATH" SCRIPT="${SCRIPT:-tools/exchange.R}" LEGS="$LEGS" \
    LEG=exchange-ubuntu-latest-4.1 bash --noprofile --norc -eo pipefail "$work/$2.sh") > "$d/out" 2>&1 || rc=$?
  if [ "$rc" != "$3" ] || ! { cat "$d/out"; cat "$d/calls" 2>/dev/null || true; } | grep -qF -- "$4"; then
    echo "FAIL $1: exit $rc, want $3 and '$4'"; sed 's/^/     /' "$d/out"; failed=1
  else
    echo "ok   $1"
  fi
}
setup() { mkdir -p "$work/$1/tools"; : > "$work/$1/tools/exchange.R"; }
leg() { mkdir -p "$work/$1/r-actions-exchange/exchange-$2"; : > "$work/$1/r-actions-exchange/exchange-$2/${3:-file}"; }

setup writes;         run writes write 0 "write r-actions-exchange/exchange-ubuntu-latest-4.1"
setup writes-nothing; WRITE_NOTHING=1 run writes-nothing write 1 "wrote no file"
setup no-script;      SCRIPT=tools/none.R run no-script write 1 "tools/none.R does not exist"

setup all; leg all ubuntu-latest-release; leg all ubuntu-latest-4.1; leg all windows-latest-release
run all check 0 "check r-actions-exchange/exchange-ubuntu-latest-release r-actions-exchange/exchange-ubuntu-latest-4.1 r-actions-exchange/exchange-windows-latest-release"

setup bad; leg bad ubuntu-latest-release; leg bad ubuntu-latest-4.1 bad; leg bad windows-latest-release
run bad check 3 "bad file in r-actions-exchange/exchange-ubuntu-latest-4.1"

# The others are still read, and the job still fails.
setup missing; leg missing ubuntu-latest-release; leg missing ubuntu-latest-4.1
run missing check 1 "no files from exchange-windows-latest-release"
grep -q '^check .*4.1$' "$work/missing/calls" || { echo "FAIL missing: the legs that arrived were not read"; failed=1; }

setup empty-leg; leg empty-leg ubuntu-latest-release; leg empty-leg ubuntu-latest-4.1
mkdir -p "$work/empty-leg/r-actions-exchange/exchange-windows-latest-release"
run empty-leg check 1 "no files from exchange-windows-latest-release"

setup none; run none check 1 "no files from exchange-ubuntu-latest-release exchange-ubuntu-latest-4.1 exchange-windows-latest-release"
exit "$failed"
