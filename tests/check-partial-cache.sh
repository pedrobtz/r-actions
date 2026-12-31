#!/usr/bin/env bash
# The container legs save what a stopped dependency install had built (#181):
# the tidy step leaves whole packages only, and the partial entry's key is
# one the restore step looks for and never the complete entry's.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work" <<'PY'
import sys, yaml
runs = []
for name, job in (("r-cmd-check.yml", "containers"), ("sanitizers.yml", "asan")):
    steps = yaml.safe_load(open(f"{sys.argv[1]}/{name}"))["jobs"][job]["steps"]
    by = {s.get("id") or s.get("name"): s for s in steps}
    restore, full, part = by["deps-cache"]["with"], by["Save the dependencies"]["with"], by["Save the dependencies built so far"]["with"]
    assert part["path"] == full["path"] == restore["path"], f"{name}: the paths differ"
    assert full["key"] == restore["key"] != part["key"], f"{name}: the keys are wrong"
    assert part["key"].startswith(restore["restore-keys"].split("\n")[0]), f"{name}: no restore key finds the partial entry"
    assert "github.run_id" in part["key"], f"{name}: a second partial save would collide with the first"
    order = [s.get("id") or s.get("name") for s in steps]
    assert order.index("deps-install") < order.index("deps-partial") < order.index("Save the dependencies built so far")
    for s in (by["deps-partial"], by["Save the dependencies built so far"]):
        assert "cancelled()" in s["if"], f"{name}: skipped once the job is stopped"
    runs.append(by["deps-partial"]["run"])
assert runs[0] == runs[1], "the two tidy steps differ"
open(f"{sys.argv[2]}/tidy.sh", "w").write(runs[0])
PY
echo "ok   the partial entry is found by the restore keys"

lib="$work/lib"; mkdir -p "$lib/fs" "$lib/cli" "$lib/00LOCK-arrow/arrow" "$lib/_cache/x"
touch "$lib/fs/DESCRIPTION" "$lib/cli/DESCRIPTION" "$lib/_cache/DESCRIPTION"
DEPS_LIB="$lib" GITHUB_OUTPUT="$work/out" bash "$work/tidy.sh" > "$work/log"
[ "$(ls "$lib" | paste -sd ' ' -)" = "cli fs" ] && grep -qx 'packages=2' "$work/out" \
  && echo "ok   lock and work directories go, built packages stay" \
  || { echo "FAIL the tidied library: $(ls "$lib")"; cat "$work/out"; exit 1; }
