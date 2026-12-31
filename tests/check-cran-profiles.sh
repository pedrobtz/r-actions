#!/usr/bin/env bash
# r-cmd-check.yml's "Compile the way CRAN does" step (id cran-flags), in the
# containers and nosuggests jobs: the CRAN flag profile each image gets.
#
# A wrong profile fails nothing visibly -- the leg stays green while checking
# with flags CRAN does not use, which is how zuproto 0.1.0 reached CRAN with a
# warning no leg had seen. So each case runs the real step, then asks make for
# the value the compiler will get: R reads Makeconf, then the user Makevars,
# and the image's own Makevars lines sit in that file ahead of ours. The image
# contents below are what the images ship, as recorded 2026-11-30.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/r-cmd-check.yml" "$work" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
for job in ("containers", "nosuggests"):
    step = next(s for s in wf["jobs"][job]["steps"] if s.get("id") == "cran-flags")
    open(f"{sys.argv[2]}/{job}.sh", "w").write(step["run"])
PY

failed=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1"; failed=1; }

cmp -s "$work/containers.sh" "$work/nosuggests.sh" \
  && ok "the containers and nosuggests steps run the same script" \
  || bad "the two cran-flags steps differ; keep them identical"

# run_step <case> <image> <makevars-input> <makeconf> <image's user Makevars>
run_step() {
  local d="$work/$1"; mkdir -p "$d/home/.R"
  printf '%s' "$4" > "$d/Makeconf"
  printf '%s' "$5" > "$d/home/.R/Makevars"
  env -u R_MAKEVARS_USER HOME="$d/home" IMAGE="$2" MAKEVARS="$3" \
    bash "$work/containers.sh" > "$d/log"
}
# value <case> <variable>: what R's make would pass for it
value() {
  local d="$work/$1"
  printf 'show:\n\t@echo "$(%s)"\n' "$2" > "$d/show.mk"
  make -s --no-print-directory -f "$d/Makeconf" -f "$d/home/.R/Makevars" -f "$d/show.mk" show
}
expect() {  # <case> <variable> <expected> <description>
  local got; got=$(value "$1" "$2")
  [ "$got" = "$3" ] && ok "$4" || bad "$4: $2 = [$got], expected [$3]"
}

H="-Werror=format-security -Wp,-D_FORTIFY_SOURCE=3 -fexceptions -fstack-protector-strong -fstack-clash-protection -fcf-protection"
UBUNTU_CONF=$'CC = gcc-16\nCXX = g++-16 -std=gnu++20\nCPPFLAGS = -I/usr/local/include\nCFLAGS = -g -O2\nC17FLAGS = -g -O2\nCXXFLAGS = -g -O2\nCXX17FLAGS = -g -O2\n'
CLANG_IMAGE=$'CC=clang-23\nCFLAGS=-O3 -Wall -pedantic -Wp,-D_FORTIFY_SOURCE=3\nC17FLAGS=-O3 -Wall -pedantic -Wp,-D_FORTIFY_SOURCE=3\nCXX=clang++-23 -stdlib=libc++\nCXXFLAGS=-O3 -Wall -pedantic -frtti -Wp,-D_FORTIFY_SOURCE=3\n'
GCC16_IMAGE=$'CFLAGS=-O3 -Wall -pedantic -Wp,-D_FORTIFY_SOURCE=3\nC17FLAGS=-O3 -Wall -pedantic -Wp,-D_FORTIFY_SOURCE=3\nCXXFLAGS=-O3 -Wall -pedantic -frtti -Wp,-D_FORTIFY_SOURCE=3\nCXX20FLAGS=-O3 -Wall -pedantic -frtti -Wp,-D_FORTIFY_SOURCE=3\n'
FEDORA_CONF=$'CC = gcc\nCXX = g++ -std=gnu++20\nCPPFLAGS = -I/usr/local/include\nCFLAGS = -g -O2\nCXXFLAGS = -g -O2\n'

# fedora-gcc, over gcc16's own clang-style -O3 lines: the published values exactly.
run_step gcc16 gcc16 cran "$FEDORA_CONF" "$GCC16_IMAGE"
expect gcc16 CFLAGS "-g -O2 -Wall -pedantic -mtune=znver5 $H -Werror=implicit-function-declaration -Wstrict-prototypes" \
  "gcc16: CFLAGS is fedora-gcc's, the image's -O3 gone"
expect gcc16 C17FLAGS "-g -O2 -Wall -pedantic -mtune=znver5 $H -Werror=implicit-function-declaration" \
  "gcc16: C17FLAGS is fedora-gcc's, without -Wstrict-prototypes"
expect gcc16 CXX20FLAGS "-g -O2 -Wall -pedantic -mtune=znver5 -Wno-ignored-attributes -Wno-parentheses $H" \
  "gcc16: CXX20FLAGS is fedora-gcc's CXXFLAGS"
expect gcc16 CC "gcc" "gcc16: CC untouched (GCC 16 defaults to C23, as CRAN's gcc does)"

# nosuggests is the same Fedora compiler with -g -O2 and no Makevars of its own.
run_step nosuggests nosuggests cran "$FEDORA_CONF" ""
expect nosuggests CXXFLAGS "-g -O2 -Wall -pedantic -mtune=znver5 -Wno-ignored-attributes -Wno-parentheses $H" \
  "nosuggests: fedora-gcc's CXXFLAGS"

# debian-gcc on Ubuntu's gcc-16.
run_step ugcc ubuntu-gcc16 cran "$UBUNTU_CONF" ""
expect ugcc CFLAGS "-g -O2 -Wall -Wstrict-prototypes -pedantic -mtune=sandybridge" "ubuntu-gcc16: debian-gcc's CFLAGS"
expect ugcc C17FLAGS "-g -O2 -Wall -pedantic -mtune=sandybridge" "ubuntu-gcc16: C17FLAGS without -Wstrict-prototypes"
expect ugcc CXX17FLAGS "-g -O2 -Wall -pedantic -mtune=sandybridge" "ubuntu-gcc16: C++ standards get debian-gcc's C++ flags"
expect ugcc CPPFLAGS "-I/usr/local/include -D_FORTIFY_SOURCE=3" "ubuntu-gcc16: CPPFLAGS keeps the image's path and adds CRAN's FORTIFY"

# debian-clang on ubuntu-clang: -O3, FORTIFY, -std=gnu23.
UCLANG_CONF=$'CC = clang-23\nCXX = clang++-23 -std=gnu++20\nCPPFLAGS = -I/usr/local/include\nCFLAGS = -g -O2\nCXXFLAGS = -g -O2\n'
run_step uclang ubuntu-clang cran "$UCLANG_CONF" ""
expect uclang CC "clang-23 -std=gnu23" "ubuntu-clang: CC gains CRAN's -std=gnu23"
expect uclang CFLAGS "-g -O3 -Wall -pedantic" "ubuntu-clang: debian-clang's -O3 replaces the image's -O2"
expect uclang CXXFLAGS "-g -O3 -Wall -pedantic" "ubuntu-clang: debian-clang's C++ flags"
expect uclang CPPFLAGS "-I/usr/local/include -D_FORTIFY_SOURCE=3" "ubuntu-clang: CRAN's FORTIFY, which clang does not default"

# fedora-clang on clang23, whose toolchain lives in its user Makevars.
run_step clang23 clang23 cran "$FEDORA_CONF" "$CLANG_IMAGE"
expect clang23 CC "clang-23 -std=gnu23" "clang23: the image's clang-23 kept, -std=gnu23 added"
expect clang23 C17FLAGS "-O3 -Wall -pedantic -Wno-strict-prototypes -Wp,-D_FORTIFY_SOURCE=3" "clang23: fedora-clang's C17FLAGS"
expect clang23 CXXFLAGS "-O3 -Wall -pedantic -frtti -Wp,-D_FORTIFY_SOURCE=3 -Wno-missing-template-arg-list-after-template-kw" \
  "clang23: fedora-clang's CXXFLAGS"
expect clang23 CXX "clang++-23 -stdlib=libc++ -std=gnu++20" "clang23: libc++ kept, CRAN's C++20 default restored"

# Fortran on clang23: flang's runtime is linked and free-form sources get the
# image's flags. A stub flang answers -print-file-name.
mkdir -p "$work/fbin"
printf '#!/bin/sh\n[ "$1" = -print-file-name=libflang_rt.runtime.a ] && echo /llvm/libflang_rt.runtime.a\n' > "$work/fbin/flang-new-23"
chmod +x "$work/fbin/flang-new-23"
run_step flang clang23 cran "$FEDORA_CONF"$'FC = gfortran\nFFLAGS = -g -O2\nFCFLAGS = -g -O2\nFLIBS = -lgfortran\n' \
  "$CLANG_IMAGE"$'FC='"$work/fbin/flang-new-23"$'\nFFLAGS=-O2 -pedantic\n'
expect flang FLIBS "-lgfortran /llvm/libflang_rt.runtime.a" "clang23: flang's runtime is linked"
expect flang FCFLAGS "-O2 -pedantic" "clang23: FCFLAGS follows the image's FFLAGS"
run_step noflang clang23 cran "$FEDORA_CONF"$'FC = gfortran\nFCFLAGS = -g -O2\nFLIBS = -lgfortran\n' "$CLANG_IMAGE"
expect noflang FLIBS "-lgfortran" "clang23: nothing is added for another Fortran compiler"

# An image with no CRAN flavor: CRAN's warning flags on top of its own.
run_step other ubuntu-next cran "$UBUNTU_CONF" ""
expect other CFLAGS "-g -O2 -Wall -pedantic -Wstrict-prototypes" "other image: warning flags appended to CFLAGS"
expect other CXX17FLAGS "-g -O2 -Wall -pedantic" "other image: and to every C++ standard"

# A caller's own lines are used as given, with no profile.
run_step custom gcc16 'CFLAGS += -DCALLER' "$FEDORA_CONF" ""
expect custom CFLAGS "-g -O2 -DCALLER" "a caller's lines replace the profile"
grep -q "CRAN profile" "$work/custom/log" && bad "a caller's lines still printed a profile" \
  || ok "no profile is announced for a caller's lines"

# R_MAKEVARS_USER is where an image keeps its Makevars; the lines go there.
d="$work/rmu"; mkdir -p "$d/home"; printf '%s' "$CLANG_IMAGE" > "$d/image.mk"
env HOME="$d/home" R_MAKEVARS_USER="$d/image.mk" IMAGE=clang23 MAKEVARS=cran \
  bash "$work/containers.sh" > /dev/null
grep -q '^CC += -std=gnu23$' "$d/image.mk" && [ ! -e "$d/home/.R/Makevars" ] \
  && ok "R_MAKEVARS_USER is appended to, never replaced" \
  || bad "the profile did not land in R_MAKEVARS_USER"

exit "$failed"
