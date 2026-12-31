#!/usr/bin/env bash
# The container jobs get R-devel binaries from r-hub's repository, which its
# Ubuntu 26.04 images fail to list: every dependency was built from source,
# and decimal's clang23 ran out of its 15 minutes. Runs the real step on fake
# images, and checks every job carries the same one, before its installs.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows" "$work" <<'PY'
import sys, yaml
wf, out = sys.argv[1:]
runs = {}
for name, job in [("r-cmd-check.yml", "containers"), ("r-cmd-check.yml", "nold"),
                  ("sanitizers.yml", "asan"), ("analyzers.yml", "fanalyzer")]:
    steps = yaml.safe_load(open(f"{wf}/{name}"))["jobs"][job]["steps"]
    at = [i for i, s in enumerate(steps) if s.get("id") == "rhub-repo"]
    assert len(at) == 1, f"{name} {job}: no rhub-repo step"
    first = min(i for i, s in enumerate(steps)
                if s.get("id") == "pre-install" or "ra_pak()" in s.get("run", ""))
    assert at[0] < first, f"{name} {job}: rhub-repo runs after an install"
    assert steps[at[0]].get("continue-on-error") is True, f"{name} {job}: rhub-repo can fail the job"
    runs[f"{name} {job}"] = steps[at[0]]["run"]
assert len(set(runs.values())) == 1, "the rhub-repo copies differ: " + ", ".join(runs)
open(f"{out}/step.R", "w").write(runs["r-cmd-check.yml containers"])
PY

cat > "$work/case.R" <<'R'
# case.R STEP HOME ARCH CXX REPOS PUBLISHED APT: runs STEP on a fake image.
a <- commandArgs(TRUE)
dir.create(file.path(a[2], "base", "R"), recursive = TRUE)
options(repos = c(CRAN = a[5]))
e <- new.env()
e$R.version <- list(major = "4", minor = "7.0", arch = a[3])
e$R.home <- function(...) a[2]
e$system2 <- function(...) a[4]
apt <- "no-apt"
e$system <- function(cmd, ...) { apt <<- if (grepl("liburiparser1", cmd)) "uriparser" else cmd; as.integer(a[7]) }
e$readLines <- function(con, ...) {
  if (con == "/etc/os-release") return(c("NAME=\"Ubuntu\"", "VERSION_ID=\"26.04\"", "ID=ubuntu"))
  if (startsWith(con, a[6])) "Package: cli" else stop("404")
}
sys.source(a[1], e)
# What a fresh R would then see.
p <- file.path(a[2], "base", "R", "Rprofile")
if (file.exists(p)) source(p)
cat("RESULT", getOption("repos"), getOption("pkg.current_platform", "none"), apt, "\n")
R

base=https://raw.githubusercontent.com/r-hub/repos/main/ubuntu-26.04/4.7
p3m=https://packagemanager.posit.co/cran/latest
failed=0 n=0
# expect NAME WANT ARCH CXX REPOS PUBLISHED [APT-STATUS]
expect() {
  n=$((n + 1))
  Rscript "$work/case.R" "$work/step.R" "$work/$n" "$3" "$4" "$5" "$6" "${7:-0}" > "$work/log" 2>&1 || true
  if grep -qxF "RESULT $2 " "$work/log"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi
}
expect "an image without the repository gets it, ahead of CRAN" "$base $p3m none no-apt" x86_64 "g++-16 -std=gnu++20" "$p3m" "$base"
expect "a libc++ image gets the libc++ binaries" "$base/libc++ $p3m x86_64-pc-linux-gnu-ubuntu-26.04-libc++ uriparser" x86_64 "clang++-23 -stdlib=libc++" "$p3m" "$base"
expect "an image that lists it is left alone" "$base none no-apt" x86_64 "g++" "$base" "$base"
expect "an image r-hub has no binaries for is left alone" "$p3m none no-apt" x86_64 "g++" "$p3m" "https://nowhere"
expect "another architecture is left alone" "$p3m none no-apt" aarch64 "g++" "$p3m" "$base"
expect "a libc++ image that lists it still gets arrow's library" "$base/libc++ none uriparser" x86_64 "clang++-23 -stdlib=libc++" "$base/libc++" "$base"
expect "without arrow's library a libc++ image builds from source" "$p3m none uriparser" x86_64 "clang++-23 -stdlib=libc++" "$p3m" "$base" 100
exit $failed
