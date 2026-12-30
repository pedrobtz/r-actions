#!/usr/bin/env bash
# The R-hub container legs install their dependencies through ra_pak (#106):
# P3M's source repository first, a retry on a download failure only, and
# cloud.r-project.org on the last attempt. Runs r-cmd-check.yml's real
# `containers` install step against a stub Rscript that fails a download
# once, and checks every container install step carries the same function.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work" <<'PY'
import sys, yaml, re
wf, out = sys.argv[1], sys.argv[2]
fns = {}
for name, job, step in [("r-cmd-check.yml", "containers", "Install dependencies"),
                        ("r-cmd-check.yml", "nosuggests", "Install hard dependencies only"),
                        ("r-cmd-check.yml", "nold", "Install dependencies"),
                        ("sanitizers.yml", "asan", "Install dependencies"),
                        ("analyzers.yml", "fanalyzer", "Install hard dependencies")]:
    j = yaml.safe_load(open(f"{wf}/{name}"))["jobs"][job]
    assert "container" in j, f"{name} {job} is not a container job"
    run = next(s for s in j["steps"] if s.get("name") == step)["run"]
    assert "Rscript -e 'pak::" not in run and 'Rscript -e "pak::' not in run, f"{name} {job}: pak called without ra_pak"
    m = re.search(r"ra_pak\(\) \{.*?\n\}\n", run, re.S)
    assert m, f"{name} {job}: no ra_pak function"
    fns[f"{name} {job}"] = m.group(0)
    if job == "containers":
        open(f"{out}/install.sh", "w").write(run)
assert len(set(fns.values())) == 1, "the ra_pak copies differ: " + ", ".join(fns)
PY

mkdir -p "$work/bin"
# A stub Rscript: logs the CRAN it was given; fails per $work/plan, one
# line per call: ok, download or compile.
cat > "$work/bin/Rscript" <<'R'
#!/bin/sh
n=$(($(cat "$WORK/calls" 2>/dev/null || echo 0) + 1)); echo "$n" > "$WORK/calls"
echo "${RA_CRAN:-none}" >> "$WORK/cran"
case "$(sed -n "${n}p" "$WORK/plan")" in
  download) echo "! Failed to download fs 2.1.0 (source)"; exit 1 ;;
  compile)  echo "error: compilation failed for package 'x'"; exit 1 ;;
  *) echo ok ;;
esac
R
printf '#!/bin/sh\nexit 0\n' > "$work/bin/sleep"
chmod +x "$work/bin/Rscript" "$work/bin/sleep"

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }
run() {   # run PLAN...: prints the step's exit status
  ( cd "$work" && rm -f calls cran && printf '%s\n' "$@" > plan && \
    env PATH="$work/bin:$PATH" WORK="$work" bash -e install.sh > log 2>&1; echo $? )
}
rc=$(run download ok ok)
check "a failed download is retried and the step passes" '[ "$rc" = 0 ] && [ "$(cat "$work/calls")" = 3 ]'
check "the first attempt asks P3M" '[ "$(head -1 "$work/cran")" = https://packagemanager.posit.co/cran/latest ]'
rc=$(run download download ok ok)
check "the last attempt falls back to the image's CRAN" '[ "$rc" = 0 ] && [ "$(sed -n 3p "$work/cran")" = none ]'
rc=$(run compile)
check "a compile error is not retried" '[ "$rc" != 0 ] && [ "$(cat "$work/calls")" = 1 ]'
rc=$(run download download download)
check "three failed downloads fail the step" '[ "$rc" != 0 ] && [ "$(cat "$work/calls")" = 3 ]'
exit $failed
