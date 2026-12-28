#!/usr/bin/env bash
# The jobs that install hard dependencies only (`nosuggests` and the
# analyzers): zucsv has zuarrow, which is not on CRAN, in LinkingTo and in
# Suggests, and pak then ignored its `Remotes` entry and failed (weekly run
# of 2026-12-26). The step under test hands pak a DESCRIPTION without the
# overlap, and the checkout itself when there is none.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work/step.R" <<'PY'
import pathlib, sys, yaml

wf_dir, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
errors, scripts, seen = [], set(), 0
for path in sorted(wf_dir.glob("*.yml")):
    for job_id, job in yaml.safe_load(path.read_text())["jobs"].items():
        steps = job.get("steps", [])
        for i, step in enumerate(steps):
            if "dependencies = NA" not in str(step.get("run", "")):
                continue
            seen += 1
            where = f"{path.name}: {job_id}"
            finder = [s for s in steps[:i] if s.get("id") == "hard-deps"]
            if not finder:
                errors.append(f"{where}: no `hard-deps` step before the install")
                continue
            scripts.add(finder[0]["run"])
            if finder[0].get("if") != step.get("if"):
                errors.append(f"{where}: the two steps run under different conditions")
            if (step.get("env") or {}).get("ROOT") != "${{ steps.hard-deps.outputs.root }}" \
                    or 'Sys.getenv("ROOT")' not in step["run"]:
                errors.append(f"{where}: the install does not read the step's root")
if seen < 2:
    errors.append(f"found {seen} installs of hard dependencies, expected at least 2")
if len(scripts) > 1:
    errors.append("the copies of the `hard-deps` step differ")
if errors:
    sys.exit("\n".join(errors))
out.write_text(scripts.pop())
PY

failed=0
# case_ name want-root want-suggests DESCRIPTION
case_() {
  local dir="$work/pkg" got sug
  rm -rf "$dir" "$work/tmp" "$work/out"; mkdir -p "$dir" "$work/tmp"; : > "$work/out"
  printf 'Package: p\nVersion: 1.0\n%s\n' "$4" > "$dir/DESCRIPTION"
  (cd "$dir" && RUNNER_TEMP="$work/tmp" GITHUB_OUTPUT="$work/out" Rscript "$work/step.R") > /dev/null
  got=$(sed -n 's/^root=//p' "$work/out"); sug=-
  if [ "$got" = "$work/tmp/hard-deps" ]; then
    sug=$(Rscript -e 'a <- commandArgs(TRUE); d <- read.dcf(a); stopifnot(d[1, "Remotes"] == "o/a@1"); cat(if ("Suggests" %in% colnames(d)) d[1, "Suggests"] else "none")' "$got/DESCRIPTION")
    got=copy
  fi
  if [ "$got|$sug" = "$2|$3" ]; then echo "ok   $1"; else
    echo "FAIL $1: got '$got|$sug', want '$2|$3'"; failed=1; fi
}
R='Remotes: o/a@1'
case_ "in LinkingTo and Suggests"        copy "testthat (>= 3.0.0)" $'LinkingTo: a\nSuggests: testthat (>= 3.0.0), a\n'"$R"
case_ "in Imports, versions, line breaks" copy "b"   $'Imports:\n    a (>= 1.0),\n    c\nSuggests:\n    a,\n    b\n'"$R"
case_ "nothing else suggested"           copy none  $'Depends: R (>= 4.1), a\nSuggests: a\n'"$R"
case_ "no overlap: the checkout"         .    -     $'LinkingTo: a\nSuggests: ab, testthat\n'"$R"
case_ "no Remotes: the checkout"         .    -     $'LinkingTo: a\nSuggests: a'
case_ "no Suggests: the checkout"        .    -     $'LinkingTo: a\n'"$R"
case_ "no dependencies: the checkout"    .    -     'Title: P'
exit "$failed"
