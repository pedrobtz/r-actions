#!/usr/bin/env bash
# A caller's `env` has to be set before the package is built, or a
# MAKEFLAGS=-j4 in it builds nothing in parallel. v1.59.0 applied it after
# the install in sanitizers.yml's ASan and UBSan jobs and in coverage.yml's
# native job, and lto.yml and rchk.yml had no `env` at all: zusmt's ASan
# legs spent 13 of 15 minutes in a one-core install, and its rchk 13 of
# 14.2 (r-actions#179).
#
# Checked on every job of every workflow that takes `env`, not just the ones
# that broke: a job that builds the package must apply the caller's env, and
# before the first step that builds it. Then the scripts themselves run: the
# apply step on a fixture, and rchk's docker run against a stub docker that
# reports what reached the container.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work" <<'PY'
import glob, os, re, sys, yaml

# Workflows that compile the package and so must let a caller build it in
# parallel. lto and rchk are here because they had no `env` before v1.60.0.
MUST = {"coverage.yml", "cran-special.yml", "gctorture.yml", "lto.yml",
        "r-cmd-check.yml", "r-mutation.yml", "rchk.yml", "sanitizers.yml",
        "threadcheck.yml", "valgrind.yml"}
# A step that builds or loads the package itself. Comment lines are dropped
# before matching, so a step that only mentions R CMD check is not one.
BUILD = re.compile(r"R CMD (INSTALL|check)\b|rcmdcheck::rcmdcheck|"
                   r"covr::package_coverage|testthat::test_local|"
                   r"pkgload::load_all|devtools::|mutator::mutate_package|"
                   r"r-lib/actions/check-r-package@")
# rchk builds inside its container; its other docker runs only read the image.
CONTAINER_BUILD = {("rchk.yml", "rchk"): "Run rchk in Docker"}
# Dependency installs build other packages, not this one.
DEPS = re.compile(r"^Install (hard )?dependencies|^Build the GitHub packages")
APPLY = ("Apply caller environment", "Write the caller environment for the container")

failed = 0
checked = 0
def bad(msg):
    global failed
    failed += 1
    print("FAIL " + msg)

seen = set()
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml"))):
    name = os.path.basename(path)
    w = yaml.safe_load(open(path))
    on = w.get(True, w.get("on")) or {}
    inputs = ((on.get("workflow_call") or {}).get("inputs")) or {}
    if "env" not in inputs:
        if name in MUST:
            bad(f"{name}: no `env` input, so a caller cannot build it in parallel")
        continue
    seen.add(name)
    if inputs["env"].get("default", None) != "":
        bad(f"{name}: `env` must default to empty, which keeps the old behaviour")
    for job, d in w["jobs"].items():
        steps = d.get("steps") or []
        def code(s):
            run = "\n".join(l for l in s.get("run", "").splitlines()
                            if not l.lstrip().startswith("#"))
            return run + "\n" + s.get("uses", "")
        builds = [i for i, s in enumerate(steps)
                  if (BUILD.search(code(s)) and not DEPS.match(s.get("name", "")))
                  or s.get("name") == CONTAINER_BUILD.get((name, job), "")]
        if not builds:
            continue
        where = f"{name} {job}"
        apply = [i for i, s in enumerate(steps) if s.get("name") in APPLY]
        if len(apply) != 1:
            bad(f"{where}: {len(apply)} steps apply the caller's env, want 1")
            continue
        a, b = apply[0], builds[0]
        checked += 1
        s = steps[a]
        if s.get("env", {}).get("CALLER_ENV") != "${{ inputs.env }}":
            bad(f"{where}: the env step does not take the input through env")
        if a > b:
            what = steps[b].get("name") or steps[b].get("uses")
            bad(f"{where}: the caller's env (step {a}) is applied after "
                f"{what!r} (step {b}) builds the package")
        else:
            print(f"ok   {where}: caller env at step {a}, before the build at step {b}")
        open(os.path.join(sys.argv[2], f"{name}-{job}.sh"), "w").write(s["run"])

if checked < 12:
    bad(f"only {checked} jobs checked; expected at least the sanitizer, "
        "coverage, r-cmd-check, valgrind, lto and rchk jobs")
sys.exit(1 if failed else 0)
PY

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

input=$'# a parallel build\nMAKEFLAGS=-j4 -l4\n\nnot a pair\nNOT_CRAN=true'
want=$'MAKEFLAGS=-j4 -l4\nNOT_CRAN=true'

# Every apply step, run: the pairs reach the job, the rest does not.
for script in "$work"/*.sh; do
  base=$(basename "$script" .sh)
  : > "$work/$base.env"
  if [ "$base" = "rchk.yml-rchk" ]; then
    out="$work/$base.out"; mkdir -p "$out"
    RUNNER_TEMP="$out" GITHUB_ENV=/dev/null CALLER_ENV="$input" bash "$script" >/dev/null 2>&1
    got=$(cat "$out/caller.env")
  else
    GITHUB_ENV="$work/$base.env" CALLER_ENV="$input" bash "$script" >/dev/null 2>&1
    got=$(cat "$work/$base.env")
  fi
  [ "$got" = "$want" ] && ok "$base: NAME=VALUE lines applied, comments and the rest dropped" \
    || bad "$base: applied [$got], want [$want]"
done

# rchk's run step against a stub docker: what the container is given.
python3 - "$root/.github/workflows/rchk.yml" "$work" <<'PY'
import sys, yaml
job = yaml.safe_load(open(sys.argv[1]))["jobs"]["rchk"]
open(f"{sys.argv[2]}/rchk-run.sh", "w").write(
    next(s for s in job["steps"] if s.get("name") == "Run rchk in Docker")["run"])
PY
mkdir -p "$work/bin" "$work/pkg"
cat > "$work/bin/docker" <<'EOF'
#!/usr/bin/env bash
# Stands in for the container: prints the env it would have been given.
while [ $# -gt 0 ]; do
  case "$1" in
    --env-file) cat "$2"; shift 2 ;;
    *) shift ;;
  esac
done
echo "Analyzed 1 functions"
EOF
chmod +x "$work/bin/docker"
printf 'Package: stub\nVersion: 0.1\n' > "$work/pkg/DESCRIPTION"
: > "$work/pkg/stub_0.1.tar.gz"
log=$(cd "$work/pkg" && PATH="$work/bin:$PATH" RUNNER_TEMP="$work/rchk.yml-rchk.out" \
      RCHK_IMAGE=stub EXCLUDE_OBJECTS='' bash "$work/rchk-run.sh" 2>&1) || true
if grep -qx 'MAKEFLAGS=-j4 -l4' <<<"$log" && grep -qx 'NOT_CRAN=true' <<<"$log"; then
  ok "rchk passes the caller's env into the container"
else
  bad "rchk's container did not get the caller's env: [$log]"
fi

exit "$failed"
