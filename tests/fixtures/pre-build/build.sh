#!/usr/bin/env bash
# The pre-build command of the pre-build self-test, shaped like a cmake
# build: absolute source paths, objects and the archive under $FUZZ_OUT, the
# C compiled with $FUZZ_CC and the C++ with $FUZZ_CXX. It also records what
# it was given, for the test to check.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$FUZZ_OUT/obj" "$FUZZ_OUT/lib"
printf 'CC=%s\nCXX=%s\nCFLAGS=%s\nCXXFLAGS=%s\n' \
  "$FUZZ_CC" "$FUZZ_CXX" "$FUZZ_CFLAGS" "$FUZZ_CXXFLAGS" > "$FUZZ_OUT/flags.txt"
# shellcheck disable=SC2086
$FUZZ_CC $FUZZ_CFLAGS -c "$here/lib/plib.c" -o "$FUZZ_OUT/obj/plib.o"
# shellcheck disable=SC2086
$FUZZ_CXX $FUZZ_CXXFLAGS -c "$here/lib/deep/plib_count.cpp" -o "$FUZZ_OUT/obj/plib_count.o"
ar rcs "$FUZZ_OUT/lib/libplib.a" "$FUZZ_OUT/obj/plib.o" "$FUZZ_OUT/obj/plib_count.o"
