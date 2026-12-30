#!/usr/bin/env bash
# Packages come from P3M first in every job, and a failed download is retried
# and then named. Checks that lint-workflows.py fails on each way to break
# that, and runs the real install scripts of threadcheck.yml and arch.yml, the
# two jobs that do not use pak, with the downloads replaced.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
p3m=https://packagemanager.posit.co/cran/latest cloud=https://cloud.r-project.org
failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }

# --- the lint rule -----------------------------------------------------------
# lint OLD NEW FILE: lints a copy in which NEW took the place of OLD.
lint() {
  rm -rf "$work/copy"; mkdir -p "$work/copy/.github"
  cp -R "$root/.github/workflows" "$work/copy/.github/"
  python3 - "$work/copy/.github/workflows/$3" "$1" "$2" <<'PY'
import sys
path, old, new = sys.argv[1:]
text = open(path).read()
assert old in text, f"{path} has no {old!r}"
open(path, "w").write(text.replace(old, new))
PY
  (cd "$work/copy" && python3 "$root/tests/lint-workflows.py") > "$work/log" 2>&1
}
check "the workflows as they are pass" '(cd "$root" && python3 tests/lint-workflows.py > "$work/log" 2>&1)'
check "another mirror in a script fails" '! lint "cran=$p3m" "cran=$cloud" threadcheck.yml && grep -q "threadcheck.yml.*another mirror" "$work/log"'
check "another mirror in an input default fails" '! lint "get(need, \"$p3m\")" "get(need, \"$cloud\")" arch.yml && grep -q "arch.yml.*another mirror" "$work/log"'
check "an install that names no mirror fails" '! lint "cran=$p3m" "cran=\$SOME_MIRROR" sanitizers.yml && grep -q "sanitizers.yml" "$work/log"'
check "setup-r with P3M off fails" '! lint "use-public-rspm: true" "use-public-rspm: false" revdep.yml && grep -q "revdep.yml.*without P3M" "$work/log"'

# --- threadcheck.yml's script ------------------------------------------------
python3 - "$root/.github/workflows" "$work" <<'PY'
import re, sys, yaml
wf, out = sys.argv[1:]
job = yaml.safe_load(open(f"{wf}/threadcheck.yml"))["jobs"]["threadcheck"]
open(f"{out}/install.sh", "w").write(
    next(s for s in job["steps"] if s.get("name") == "Install dependencies")["run"])
doc = yaml.safe_load(open(f"{wf}/arch.yml"))
found = [s["default"] for s in doc[True]["workflow_call"]["inputs"].values()
         if "install.packages" in str(s.get("default"))]
assert len(found) == 1, found
open(f"{out}/arch.R", "w").write(re.fullmatch(r"Rscript -e '([^']*)'\n?", found[0]).group(1))
PY
mkdir -p "$work/bin"
cat > "$work/bin/R" <<'R'
#!/bin/sh
echo "$RA_CRAN" >> "$WORK/cran"
case "$(sed -n "$(wc -l < "$WORK/cran" | tr -d ' ')p" "$WORK/plan")" in
  # What R prints. The status is 0: a failed download is only a warning.
  download) echo "  download of package ‘bit64’ failed" ;;
  index) echo "  unable to access index for repository $RA_CRAN/src/contrib:" ;;
  compile) echo "ERROR: compilation failed for package ‘x’"; exit 1 ;;
esac
R
printf '#!/bin/sh\nexit 0\n' > "$work/bin/sleep"
chmod +x "$work/bin/R" "$work/bin/sleep"
run() {
  rm -f "$work/cran"; printf '%s\n' "$@" > "$work/plan"
  env PATH="$work/bin:$PATH" WORK="$work" RTC="$work/bin/R" bash -e "$work/install.sh" > "$work/log" 2>&1 && rc=0 || rc=$?
  asked=$(paste -sd' ' "$work/cran")
}
run ok
check "one good attempt asks P3M alone" '[ $rc = 0 ] && [ "$asked" = "$p3m" ]'
run download ok
check "a download that only warned is tried again" '[ $rc = 0 ] && [ "$asked" = "$p3m $p3m" ]'
run index download ok
check "the last attempt asks cloud.r-project.org" '[ $rc = 0 ] && [ "$asked" = "$p3m $p3m $cloud" ]'
run download download download
check "three failed downloads fail the step, which says so" '[ $rc = 1 ] && grep -q "::error::A dependency could not be downloaded" "$work/log"'
run compile
check "a compile error is not tried again" '[ $rc = 1 ] && [ "$asked" = "$p3m" ]'

# --- arch.yml's default command ----------------------------------------------
cat > "$work/stub.R" <<'R'
have <- character()
installed.packages <- function(...) matrix("", length(have), 0L, dimnames = list(have, NULL))
install.packages <- function(p, repos) {
  cat(repos, p, "\n", file = "asked", append = TRUE)
  lost <- if (grepl("posit", repos)) Sys.getenv("LOST") else ""
  if (nzchar(lost)) warning("download of package ", sQuote(lost), " failed")
  have <<- c(have, setdiff(p, c(lost, "broken")))
}
R
arch() {   # arch LOST SUGGESTS
  rm -f "$work/asked"; printf 'Package: p\nVersion: 1\nImports: a\nSuggests: %s\n' "$2" > "$work/DESCRIPTION"
  (cd "$work" && LOST=$1 Rscript -e 'source("stub.R"); source("arch.R")') > "$work/log" 2>&1 && rc=0 || rc=$?
}
arch "" b
check "arch asks P3M alone" '[ $rc = 0 ] && [ "$(cat "$work/asked")" = "$p3m a b " ]'
arch a b
check "arch takes what P3M lost from cloud.r-project.org" '[ $rc = 0 ] && [ "$(tail -1 "$work/asked")" = "$cloud a " ]'
arch "" broken
check "arch does not build a broken package twice" '[ $rc = 0 ] && [ "$(wc -l < "$work/asked" | tr -d " ")" = 1 ]'
exit $failed
