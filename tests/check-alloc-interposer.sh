#!/usr/bin/env bash
# Builds alloc-failure.yml's interposer from the workflow itself and runs
# ordinary programs under it, then holds exempt-callers to its contract on a
# library that allocates, through the interposer and the range step.
#
# The interposer shipped aborting every process that freed arena memory,
# with or without an injected failure: glibc's free() rejected the pointer
# at exit. Every swept run was then a "crash", so the job could only ever
# report its own bug. Nothing caught it because the source lives inside a
# YAML heredoc that nothing compiled until a consumer's weekly run.
#
# Extracting the source from the workflow, rather than keeping a copy here,
# is the point: a copy would pass while the shipped one stayed broken.
set -euo pipefail

workflow=".github/workflows/alloc-failure.yml"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The heredoc body, with the step's indentation removed.
awk '
  /cat > failmalloc.c <<.CSRC./ { on = 1; next }
  on && /^[[:space:]]*CSRC[[:space:]]*$/ { exit }
  on { sub(/^          /, ""); print }
' "$workflow" > "$work/failmalloc.c"

if ! grep -q 'LD_PRELOAD\|dlsym' "$work/failmalloc.c"; then
  echo "::error::could not extract the interposer source from $workflow"
  exit 1
fi

gcc -shared -fPIC -O1 -Wall -Werror -o "$work/failmalloc.so" "$work/failmalloc.c" -ldl
echo "ok  interposer compiles"

fail=0
run() {
  local label="$1"; shift
  set +e
  "$@" >"$work/out" 2>&1
  local status=$?
  set -e
  if [ "$status" -ne 0 ]; then
    echo "::error::$label exited $status under the interposer"
    sed -n '1,10p' "$work/out"
    fail=1
  else
    echo "ok  $label"
  fi
}

# No injection: the interposer must be invisible. perl frees arena memory at
# exit, which is what the shipped version aborted on.
run "perl, no injection" env LD_PRELOAD="$work/failmalloc.so" perl -e 1
run "sh, no injection"   env LD_PRELOAD="$work/failmalloc.so" sh -c true

# Counting must work, or the sweep has no range.
env LD_PRELOAD="$work/failmalloc.so" ALLOC_COUNT_FILE="$work/count" perl -e 1 || true
count="$(cat "$work/count" 2>/dev/null || echo 0)"
if [ "$count" -le 0 ]; then
  echo "::error::the interposer counted no allocations"
  fail=1
else
  echo "ok  counted $count allocations"
fi

# Injection must reach the program. The probe allocates in a loop, checks
# every result, and reports the first NULL through its exit status -- no
# stdio, whose buffer would be one more allocation. The count also includes
# the interposer's own fopen() at exit, so try the last few positions and
# expect one of them to land in the loop.
cat > "$work/probe.c" <<'CSRC'
#include <stdlib.h>
int main(void) {
  void *p[64];
  int i, missed = -1;
  for (i = 0; i < 64; i++) {
    p[i] = malloc(32);
    if (p[i] == NULL && missed < 0) missed = i;
  }
  for (i = 0; i < 64; i++) free(p[i]);
  return missed < 0 ? 100 : missed;
}
CSRC
gcc -O0 -o "$work/probe" "$work/probe.c"
set +e
env LD_PRELOAD="$work/failmalloc.so" ALLOC_COUNT_FILE="$work/pcount" "$work/probe"
set -e
total="$(cat "$work/pcount")"
hit=""
for n in $((total - 3)) $((total - 2)) $((total - 1)) "$total"; do
  set +e
  env LD_PRELOAD="$work/failmalloc.so" ALLOC_FAIL_AT="$n" "$work/probe"
  status=$?
  set -e
  if [ "$status" -lt 64 ]; then hit="$n (loop allocation #$status)"; break; fi
done
if [ -z "$hit" ]; then
  echo "::error::no ALLOC_FAIL_AT near the end of the probe ($total) failed its allocations"
  fail=1
else
  echo "ok  ALLOC_FAIL_AT=$hit returned NULL to the program"
fi

# exempt-callers: an allocation called from a matching object is neither
# counted nor failed. The library below allocates through all three entry
# points; the program around it allocates on its own too, and its exit status
# says whose allocation came back NULL: 200 the library's, 1 to 16 the
# program's loop, 0 nobody's. With an argument it calls the library once
# and stops, which is the range step's baseline. -O0 keeps gcc from deleting
# a malloc whose block is freed unused.
cat > "$work/xlib.c" <<'CSRC'
#include <stdlib.h>
int xlib_alloc(int k) {
  int nulls = 0;
  for (int i = 0; i < k; i++) {
    void *a = malloc(32);
    void *b = calloc(4, 8);
    void *c = realloc(a, 64);
    nulls += (a == NULL) + (b == NULL) + (c == NULL);
    free(b);
    free(c ? c : a);
  }
  return nulls;
}
CSRC
cat > "$work/xprobe.c" <<'CSRC'
#include <stdlib.h>
int xlib_alloc(int k);
int main(int argc, char **argv) {
  void *p[16];
  int i, missed = -1, nulls = xlib_alloc(10);
  (void) argv;
  if (argc > 1) return nulls ? 200 : 0;
  for (i = 0; i < 16; i++) {
    p[i] = malloc(32);
    if (p[i] == NULL && missed < 0) missed = i;
  }
  for (i = 0; i < 16; i++) free(p[i]);
  nulls += xlib_alloc(10);
  if (nulls) return 200;
  return missed < 0 ? 0 : missed + 1;
}
CSRC
gcc -O0 -shared -fPIC -o "$work/libxprobe.so" "$work/xlib.c"
gcc -O0 -o "$work/xprobe" "$work/xprobe.c" -L"$work" -lxprobe -Wl,-rpath,"$work"

count_of() {   # count_of EXEMPT: "counted exempted" for one full xprobe run
  env LD_PRELOAD="$work/failmalloc.so" ALLOC_EXEMPT_CALLERS="$1" \
    ALLOC_COUNT_FILE="$work/xcount" ALLOC_EXEMPT_COUNT_FILE="$work/xexempt" \
    "$work/xprobe" >/dev/null 2>&1 || true
  echo "$(cat "$work/xcount") $(cat "$work/xexempt")"
}
check() { if eval "$2"; then echo "ok  $1"; else echo "::error::$1"; fail=1; fi; }

read -r plain plain_ex <<<"$(count_of "")"
read -r ex ex_ex <<<"$(count_of "nomatch||libxprobe")"
read -r miss miss_ex <<<"$(count_of "nomatch")"
# Twenty passes of malloc, calloc and realloc in the library.
check "exempt: the library's 60 allocations are not counted ($plain -> $ex)" \
  '[ $((plain - ex)) -eq 60 ] && [ "$ex_ex" -eq 60 ] && [ "$plain_ex" -eq 0 ]'
check "exempt: a pattern that matches nothing changes nothing" \
  '[ "$miss" -eq "$plain" ] && [ "$miss_ex" -eq 0 ]'

# Every counted position with the library exempt: none fails the library's
# allocations, and all 16 of the program's own are reached.
lib_hit=0 own_hit=0
for n in $(seq 1 "$ex"); do
  set +e
  env LD_PRELOAD="$work/failmalloc.so" ALLOC_EXEMPT_CALLERS="libxprobe" \
    ALLOC_FAIL_AT="$n" "$work/xprobe" >/dev/null 2>&1
  status=$?
  set -e
  [ "$status" -ne 200 ] || lib_hit=$((lib_hit + 1))
  if [ "$status" -ge 1 ] && [ "$status" -le 16 ]; then own_hit=$((own_hit + 1)); fi
done
check "exempt: no position failed the library's allocations" '[ "$lib_hit" -eq 0 ]'
check "exempt: $own_hit positions failed the program's own" '[ "$own_hit" -eq 16 ]'

# The same sweep without the exemption reaches the library at each of its
# 60, so the one above is not passing because the library never allocates.
lib_hit=0
for n in $(seq 1 "$plain"); do
  set +e
  env LD_PRELOAD="$work/failmalloc.so" ALLOC_FAIL_AT="$n" "$work/xprobe" >/dev/null 2>&1
  status=$?
  set -e
  [ "$status" -ne 200 ] || lib_hit=$((lib_hit + 1))
done
check "not exempt: $lib_hit positions failed the library's allocations" '[ "$lib_hit" -eq 60 ]'

# The range step itself, with the interposer built above: the floor and the
# total both leave the exempt allocations out, so position N names the same
# allocation in the baseline, the total and the sweep.
python3 - "$workflow" "$work/range.sh" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
steps = {s.get("id"): s for s in wf["jobs"]["alloc-failure"]["steps"]}
# Every run under the interposer, measured or swept, sees the same list.
for sid in ("range", "sweep"):
    got = steps[sid].get("env", {}).get("ALLOC_EXEMPT_CALLERS")
    assert got == "${{ inputs.exempt-callers }}", f"step {sid} does not pass exempt-callers: {got!r}"
assert "${{" not in steps["range"]["run"], "range script interpolates ${{ }}; pass it through env:"
open(sys.argv[2], "w").write(steps["range"]["run"])
PY
range() {   # range EXEMPT: prints the step's exit status; outputs in range.out
  ( cd "$work" && rm -f floor.count total.count exempt.count && : > range.out && \
    env GITHUB_WORKSPACE="$work" GITHUB_OUTPUT="$work/range.out" \
      BASELINE_COMMAND="$work/xprobe startup" RUN_COMMAND="$work/xprobe" CAP=1000 \
      ALLOC_EXEMPT_CALLERS="$1" bash "$work/range.sh" > "$work/range.log" 2>&1; echo $? )
}
out() { sed -n "s/^$1=//p" "$work/range.out"; }
rc=$(range "")
floor_p=$(out floor) total_p=$(out total)
rc_e=$(range "libxprobe")
floor_e=$(out floor) total_e=$(out total) exempted=$(out exempted)
check "range: runs with and without exempt-callers" '[ "$rc" = 0 ] && [ "$rc_e" = 0 ]'
check "range: the floor leaves out the baseline's 30 ($floor_p -> $floor_e)" \
  '[ $((floor_p - floor_e)) -eq 30 ]'
check "range: the total leaves out the workload's 60 ($total_p -> $total_e)" \
  '[ $((total_p - total_e)) -eq 60 ] && [ "$exempted" -eq 60 ]'
for bad in "nomatch" "lib xprobe" "|" "$(printf 'p%d|' $(seq 1 17))"; do
  rc=$(range "$bad")
  check "range: refuses exempt-callers \"${bad:0:24}\"" \
    '[ "$rc" = 1 ] && grep -q "::error::exempt-callers" "$work/range.log"'
done

# The shell that starts the command is neither counted nor failed (#161). Here
# it outlives the program, so its own count would be the last one written.
range_sh() {   # range_sh: the range step with a shell around the same programs
  ( cd "$work" && rm -f floor.count total.count exempt.count && : > range.out && \
    env GITHUB_WORKSPACE="$work" GITHUB_OUTPUT="$work/range.out" ALLOC_EXEMPT_CALLERS="" CAP=1000 \
      BASELINE_COMMAND="$work/xprobe startup; s=\$?; X=\$(pwd); exit \$s" \
      RUN_COMMAND="$work/xprobe; s=\$?; X=\$(pwd); exit \$s" \
      bash "$work/range.sh" > "$work/range.log" 2>&1; echo $? )
}
rc=$(range_sh)
check "range: a shell around the workload changes neither figure ($(out floor), $(out total))" \
  '[ "$rc" = 0 ] && [ "$(out floor)" = "$floor_p" ] && [ "$(out total)" = "$total_p" ]'
shell_hit=0
for n in $(seq 1 60); do
  env LD_PRELOAD="$work/failmalloc.so" ALLOC_FAIL_AT="$n" sh -c 'x=1; y=$x$x; exit 0' >/dev/null 2>&1 || shell_hit=$((shell_hit + 1))
done
check "no position fails the shell's own allocations" '[ "$shell_hit" -eq 0 ]'

exit "$fail"
