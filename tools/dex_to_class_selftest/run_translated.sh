#!/usr/bin/env bash
# Tachianime — executes classes translated from a DEX image on the vendored
# bjvm interpreter (Linux self-test only; the app uses the same bridge).
#
# Usage: run_translated.sh <fixture.dex with converted classes in outdir/classes> <outdir>
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/tools/dex_to_class_selftest"
OUT="$2"
BUILD_DIR="${BJVM_BUILD_DIR:-${TMPDIR:-/tmp}/tachianime-bjvm-selftest}"
OBJ_DIR="$BUILD_DIR/obj"

# Build bjvm + bridge objects on first use.
if [ ! -d "$OBJ_DIR" ] || ! ls "$OBJ_DIR"/*.o >/dev/null 2>&1; then
    echo "translated execution: building bjvm objects via tools/bjvm_selftest/build_and_run.sh"
    bash "$ROOT/tools/bjvm_selftest/build_and_run.sh" >/dev/null
fi

ZLIB_LIB=""
if [ -f "$BUILD_DIR/zlib-1.3.1/libz.a" ]; then
    ZLIB_LIB="$BUILD_DIR/zlib-1.3.1/libz.a"
else
    ZLIB_LIB="-lz"
fi

"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror \
    -I "$ROOT/Vendor/bjvm/bridge" \
    "$HERE/run_translated.c" \
    $(find "$OBJ_DIR" -name '*.o' ! -name 'run_bjvm_selftest.o' ! -name 'bridge_probe.o' ! -name 'run_translated.o' | sort) \
    "$ZLIB_LIB" -lm -lpthread \
    -o "$OUT/run_translated"

JVM_RUNTIME_DIR="${JVM_RUNTIME_DIR:-$ROOT/Resources/JvmRuntime}"
JDK_JAR="$JVM_RUNTIME_DIR/jdk23.jar"
if [ ! -f "$JDK_JAR" ]; then
    echo "translated execution: jdk23.jar missing; run scripts/fetch_jvm_runtime.sh" >&2
    exit 1
fi
JDK_DIR=$(cd "$(dirname "$JDK_JAR")" && pwd)
JDK_ARG="./$(basename "$JDK_JAR")"

(cd "$JDK_DIR" && "$OUT/run_translated" "$JDK_ARG" "$OUT/classes")
