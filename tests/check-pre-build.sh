#!/usr/bin/env bash
# fuzz.yml's `pre-build`, `link-flags` and `reach-sources`, run for real: the
# Collect, Build and Fuzz reach steps on a fixture whose code under test is
# all in a static library (C and C++) that pre-build makes, with `sources`
# empty. A library built without the flags it was handed still links and
# fuzzes, so the checks are on what it was built with: ASan sees its heap
# overflow, and the reach table counts its files and not the harness. Needs
# clang with libFuzzer and llvm: CI only, or a Linux container.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
fx="$root/tests/fixtures/pre-build"

python3 - "$root/.github/workflows/fuzz.yml" "$work" <<'PY'
import sys, yaml
steps = yaml.safe_load(open(sys.argv[1]))["jobs"]["fuzz"]["steps"]
for sid in ("sources", "build", "reach"):
    open(f"{sys.argv[2]}/{sid}.sh", "w").write(next(s for s in steps if s.get("id") == sid)["run"])
PY

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }
want() {   # want FILE PATTERN WHAT
  if grep -q -- "$2" "$1"; then ok "$3"; else bad "$3: no \`$2\` in $1"; sed 's/^/     /' "$1"; fi
}

d="$work/checkout"; mkdir -p "$d" "$work/tmp"
cp -R "$fx/." "$d/"
LINK='$FUZZ_OUT/lib/libplib.a ${FUZZ_OUT}/lib/libplib.a -lstdc++'
step() {   # step NAME [VAR=VALUE ...]: runs the step in the checkout
  local name=$1; shift
  ( cd "$d" && env GITHUB_WORKSPACE="$d" GITHUB_STEP_SUMMARY="$work/summary.md" \
      GITHUB_ENV="$work/env" RUNNER_TEMP="$work/tmp" "$@" bash "$work/$name.sh" )
}

# --- Collect the sources ---------------------------------------------------
rc=0; step sources SOURCES="" EXCLUDES="" HARNESS=harness.c LINK_FLAGS="$LINK" > "$work/s.log" 2>&1 || rc=$?
[ "$rc" = 0 ] && [ ! -s "$d/sources.txt" ] && ok "sources: empty is allowed when link-flags is set" \
  || { bad "sources: exit $rc with link-flags"; cat "$work/s.log"; }
rc=0; step sources SOURCES="" EXCLUDES="" HARNESS=harness.c LINK_FLAGS="" > "$work/s.log" 2>&1 || rc=$?
[ "$rc" = 1 ] && ok "sources: empty without link-flags still fails" || bad "sources: exit $rc without link-flags, want 1"
: > "$d/sources.txt"

# --- Build the fuzz target -------------------------------------------------
build() {   # build PRE_BUILD
  step build HARNESS=harness.c CFLAGS_IN="-g -O1 -fno-omit-frame-pointer" \
    SANITIZERS=fuzzer,address,undefined EMBED_R=false PRE_BUILD="$1" LINK_FLAGS="$LINK"
}
rc=0; build "bash build.sh" > "$work/b.log" 2>&1 || rc=$?
if [ "$rc" = 0 ] && [ -x "$d/fuzz-target" ]; then ok "build: pre-build and link-flags make a target"
else bad "build: exit $rc"; cat "$work/b.log"; exit 1; fi
flags="$work/tmp/fuzz-out/fuzz/flags.txt"
want "$flags" '^CFLAGS=-g -O1 -fno-omit-frame-pointer -fsanitize=fuzzer-no-link,address,undefined$' \
  "build: FUZZ_CFLAGS is cflags with fuzzer-no-link for fuzzer"
want "$flags" '^CXXFLAGS=-g -O1 -fno-omit-frame-pointer -fsanitize=fuzzer-no-link,address,undefined$' \
  "build: FUZZ_CXXFLAGS is the same"
want "$flags" '^CC=clang$' "build: FUZZ_CC is clang"
want "$flags" '^CXX=clang++$' "build: FUZZ_CXX is clang++"

printf 'aeiou' > "$work/fine"; printf 'BUGxyz' > "$work/bug"
( cd "$d" && ./fuzz-target "$work/fine" ) > "$work/fine.log" 2>&1 \
  && ok "build: the target runs an ordinary input" || { bad "build: the target failed on an ordinary input"; cat "$work/fine.log"; }
rc=0; ( cd "$d" && ./fuzz-target "$work/bug" ) > "$work/bug.log" 2>&1 || rc=$?
[ "$rc" != 0 ] && grep -q 'heap-buffer-overflow' "$work/bug.log" && grep -q 'plib.c' "$work/bug.log" \
  && ok "build: ASan catches the library's overflow, so pre-build used FUZZ_CFLAGS" \
  || { bad "build: no ASan report from the library (exit $rc)"; sed 's/^/     /' "$work/bug.log" | head -30; }

rc=0; build "exit 3" > "$work/b.log" 2>&1 || rc=$?
[ "$rc" != 0 ] && grep -q '::error::pre-build failed' "$work/b.log" \
  && ok "build: a failing pre-build fails the step" || { bad "build: a failing pre-build exited $rc"; cat "$work/b.log"; }

# --- Fuzz reach --------------------------------------------------------------
rm -rf "$d/corpus"; mkdir -p "$d/corpus"
printf 'aeiou' > "$d/corpus/a"; printf 'xyz' > "$d/corpus/b"; printf 'BU' > "$d/corpus/c"
reach() {   # reach REACH_SOURCES
  step reach HARNESS=harness.c CFLAGS_IN="-g -O1" EMBED_R=false FLOOR=0 \
    PRE_BUILD="bash build.sh" LINK_FLAGS="$LINK" REACH_SOURCES="$1"
}
rc=0; reach $'lib/**/*.c\nlib/**/*.cpp' > "$work/r.log" 2>&1 || rc=$?
[ "$rc" = 0 ] && ok "reach: runs on the pre-build library" || { bad "reach: exit $rc"; cat "$work/r.log"; exit 1; }
rflags="$work/tmp/fuzz-out/reach/flags.txt"
want "$rflags" '^CFLAGS=-g -O1 -fsanitize=fuzzer-no-link -fprofile-instr-generate -fcoverage-mapping$' \
  "reach: pre-build ran again with the coverage flags"
[ "$(wc -l < "$d/reach-sources.txt" | tr -d ' ')" = 2 ] && ok "reach: reach-sources expands to the two files" \
  || { bad "reach: reach-sources.txt"; cat "$d/reach-sources.txt"; }
want "$d/fuzz-reach.txt" '^| `lib/plib.c` |' "reach: the C file is in the table"
want "$d/fuzz-reach.txt" '^| `lib/deep/plib_count.cpp` |' "reach: \`**\` finds the C++ file two directories down"
if grep -q 'harness.c' "$d/fuzz-reach.txt"; then bad "reach: the harness is counted"; else ok "reach: the harness is not counted"; fi
want "$d/fuzz-reach.txt" '^lib/plib.c:[0-9]* plib_unused$' "reach: the library function nothing calls is listed"
if grep -q 'plib_check$' "$d/fuzz-reach.txt"; then bad "reach: plib_check, which every input enters, is listed as unentered"
else ok "reach: the corpus is counted in the library"; fi

rc=0; reach 'lib/**/*.rs' > "$work/r.log" 2>&1 || rc=$?
[ "$rc" = 1 ] && grep -q "reach-sources: 'lib/\*\*/\*.rs' matches no file" "$work/r.log" \
  && ok "reach: a reach-sources glob that matches nothing fails" || { bad "reach: exit $rc for a glob matching nothing"; cat "$work/r.log"; }

exit $failed
