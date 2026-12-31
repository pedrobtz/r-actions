#!/usr/bin/env bash
# sanitizers.yml's two instrumentation checks and its report step, run for
# real against a stub R and nm. A shared object with nothing for UBSan to
# check has no __ubsan symbol though every compile had the flag (zutempo#19),
# and must pass; one compiled without the flag must not. And when an earlier
# step stopped the job, the report step must not read as a finding (#93).
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

python3 - "$root/.github/workflows/sanitizers.yml" "$work" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["sanitizers"]["steps"]
for sid in ("ubsan-install", "ubsan-verify", "ubsan-reports"):
    open(f"{sys.argv[2]}/{sid}.sh", "w").write(next(s for s in steps if s.get("id") == sid)["run"])
PY
cat > "$work/bin/R" <<'SH'
#!/bin/sh
for a in "$@"; do case "$a" in --library=*) lib=${a#--library=} ;; esac; done
mkdir -p "$lib/p/libs"; : > "$lib/p/libs/p.so"; cat "$COMPILES"
SH
printf '#!/bin/sh\ncat "$SYMBOLS"\n' > "$work/bin/nm"
chmod +x "$work/bin/R" "$work/bin/nm"

san='clang -I/usr/include -fpic -g -O2 -fsanitize=undefined -fno-sanitize=function -c'
printf '%s init.c -o init.o\n%s a.c -o a.o\nclang -shared -o p.so init.o a.o\n' "$san" "$san" > "$work/flagged"
printf '%s init.c -o init.o\nclang -fpic -O2 -c a.c -o a.o\n' "$san" > "$work/one-without"
echo '* installing *source* package' > "$work/no-compiles"
echo ' U __ubsan_handle_add_overflow' > "$work/ubsan"; echo ' T R_init_p' > "$work/none"

failed=0
# expect WHAT STATUS SYMBOLS COMPILES: both checks, on an install and on the
# one R CMD check left behind.
expect() {
  local s rc d="$work/pkg"
  rm -rf "$d"; mkdir -p "$d/src" "$d/check/p.Rcheck/p/libs" "$d/tmp"
  : > "$d/check/p.Rcheck/p/libs/p.so"; cp "$work/$4" "$d/check/p.Rcheck/00install.out"
  for s in ubsan-install ubsan-verify; do
    rc=0; ( cd "$d" && env PATH="$work/bin:$PATH" RUNNER_TEMP="$d/tmp" SYMBOLS="$work/$3" COMPILES="$work/$4" \
      bash -e "$work/$s.sh" ) > "$work/log" 2>&1 || rc=$?
    if [ "$rc" = "$2" ]; then echo "ok   $s: $1"; else echo "FAIL $s: $1 (exit $rc)"; cat "$work/log"; failed=1; fi
  done
}
expect "a __ubsan symbol is proof" 0 ubsan no-compiles
expect "no symbol, and the flag on every compile, passes" 0 none flagged
expect "no symbol and one compile without the flag fails" 1 none one-without
expect "no symbol and no compile to read fails" 1 none no-compiles

report() {   # report [UBSAN_REPORTS]: leaves $rc
  rc=0; env -u UBSAN_REPORTS ${1:+UBSAN_REPORTS="$1"} COMPILER=gcc GITHUB_STEP_SUMMARY=/dev/null \
    bash -e "$work/ubsan-reports.sh" > "$work/log" 2>&1 || rc=$?
}
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }
report; check "reports: a job stopped earlier is not a finding" '[ "$rc" = 0 ] && grep -q "UBSan did not run" "$work/log"'
mkdir "$work/r"; report "$work/r"; check "reports: none passes" '[ "$rc" = 0 ] && grep -q "No UBSan reports" "$work/log"'
echo 'a.c:1:2: runtime error: signed integer overflow' > "$work/r/ubsan.1"
report "$work/r"; check "reports: one fails" '[ "$rc" = 1 ] && grep -q "1 distinct site" "$work/log"'
exit "$failed"
