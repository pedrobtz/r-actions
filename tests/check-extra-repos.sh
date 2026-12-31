#!/usr/bin/env bash
# DESCRIPTION's Additional_repositories reach the installs (#162), and
# threadcheck.yml's dependencies meet DESCRIPTION's version bounds (#164).
# Runs both real steps. Needs R.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/threadcheck.yml" "$work" <<'PY'
import sys, yaml
steps = [s for j in yaml.safe_load(open(sys.argv[1]))["jobs"].values() for s in j.get("steps", [])]
run = {s["id"]: s["run"] for s in steps if "id" in s and "run" in s}
open(f"{sys.argv[2]}/repos.R", "w").write(run["extra-repos"])
open(f"{sys.argv[2]}/bounds.sh", "w").write(run["bounds"].replace("/tmp/bounds.R", f"{sys.argv[2]}/bounds.R"))
PY

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }

mkdir -p "$work/home" "$work/pkg"
repos() {   # repos FIELD-LINE: what a later R session has for repos
  printf 'options(repos = c(RSPM = "https://p3m.example", CRAN = "https://cran.example"))\n' > "$work/home/.Rprofile"
  printf 'Package: x\nVersion: 1.0\n%s' "$1" > "$work/pkg/DESCRIPTION"
  ( cd "$work/pkg" && HOME="$work/home" R_USER="$work/home" Rscript "$work/repos.R" > "$work/log" 2>&1 &&
    HOME="$work/home" R_USER="$work/home" Rscript -e 'cat(getOption("repos"))' )
}
base="https://p3m.example https://cran.example"
check "no field changes nothing" '[ "$(repos "")" = "$base" ] && [ "$(wc -l < "$work/home/.Rprofile")" -eq 1 ]'
check "one repository is added after the others" \
  '[ "$(repos "Additional_repositories: https://a.example
")" = "$base https://a.example" ]'
check "several, over two lines" \
  '[ "$(repos "Additional_repositories: https://a.example,
    https://b.example
")" = "$base https://a.example https://b.example" ]'
check "a quote in the field stays text" \
  '[ "$(repos "Additional_repositories: https://a.example/\")\")
")" = "$base https://a.example/\")\")" ]'

# Two installed packages; install.packages() is a stand-in that writes the
# version $NEW and records what it was asked for.
lib="$work/lib"; mkdir -p "$lib"
put() { mkdir -p "$lib/$1"; printf 'Package: %s\nVersion: %s\n' "$1" "$2" > "$lib/$1/DESCRIPTION"; }
cat > "$work/profile.R" <<'R'
install.packages <- function(pkgs, ...) for (p in pkgs) {
  cat(p, "\n", file = Sys.getenv("ASKED"), append = TRUE)
  writeLines(c(paste("Package:", p), paste("Version:", Sys.getenv("NEW"))), file.path(Sys.getenv("LIB"), p, "DESCRIPTION"))
}
R
bounds() {   # bounds NEW: prints the step's exit status
  put withr 3.0.2; put cli 3.6.0; : > "$work/asked"
  ( cd "$work/pkg"; rc=0; RTC=R R_PROFILE_USER="$work/profile.R" R_LIBS="$lib" LIB="$lib" ASKED="$work/asked" NEW="$1" \
      bash "$work/bounds.sh" > "$work/log" 2>&1 || rc=$?; echo $rc )
}
printf 'Package: x\nVersion: 1.0\nDepends: R (>= 99.0)\nImports: cli (>= 3.6.0), notinstalled (>= 1.0)\nSuggests: withr (>=3.0.3), tools\n' > "$work/pkg/DESCRIPTION"
check "a package below its bound is installed again, and only that one" \
  '[ "$(bounds 3.0.3)" = 0 ] && [ "$(tr -d " " < "$work/asked" | sort -u)" = withr ]'
check "one that still misses it fails by name" \
  '[ "$(bounds 3.0.1)" = 1 ] && grep -q "::error::withr 3.0.1 does not meet" "$work/log"'
printf 'Package: x\nVersion: 1.0\nImports: cli\n' > "$work/pkg/DESCRIPTION"
check "no bounds, nothing to do" '[ "$(bounds 9)" = 0 ] && [ ! -s "$work/asked" ]'
exit $failed
