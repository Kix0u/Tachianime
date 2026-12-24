#!/usr/bin/env bash
# Tachianime — JVM backend self-test.
#
# Runs the historical CDalvikVM API self-test (tools/dalvik_selftest/selftest.c)
# against the bjvm-backed engine: real DEX -> class translation, bjvm execution
# and host native shims. Linux only (the app uses the same C code through Xcode).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
OUT="${TMPDIR:-/tmp}/tachianime-jvm-backend-selftest"
BUILD_DIR="${BJVM_BUILD_DIR:-${TMPDIR:-/tmp}/tachianime-bjvm-selftest}"
OBJ_DIR="$BUILD_DIR/obj"
mkdir -p "$OUT"

if [ ! -d "$OBJ_DIR" ] || ! ls "$OBJ_DIR"/*.o >/dev/null 2>&1; then
    echo "jvm backend selftest: building bjvm objects"
    bash "$ROOT/tools/bjvm_selftest/build_and_run.sh" >/dev/null
fi

python3 "$ROOT/tools/dalvik_selftest/make_fixture.py" "$OUT/fixture.dex" >/dev/null

ZLIB_LIB="-lz"
if [ -f "$BUILD_DIR/zlib-1.3.1/libz.a" ]; then
    ZLIB_LIB="$BUILD_DIR/zlib-1.3.1/libz.a"
fi

SRC="$ROOT/TachianimeKit/Sources/CDalvikVM"
"${CC:-cc}" -std=c11 -O1 -g -Wall -Wextra -Werror \
    -I "$SRC" -I "$SRC/include" -I "$ROOT/Vendor/bjvm/bridge" \
    "$ROOT/tools/dalvik_selftest/selftest.c" \
    "$SRC/DexParser.c" "$SRC/DexToClass.c" "$SRC/NativeStubs.c" "$SRC/JvmBackend.c" \
    $(find "$OBJ_DIR" -name '*.o' ! -name 'run_bjvm_selftest.o' ! -name 'bridge_probe.o' ! -name 'run_translated.o' | sort) \
    "$ZLIB_LIB" -lm -lpthread \
    -o "$OUT/jvm_backend_selftest"

export TACHIANIME_JVM_RUNTIME_DIR="${TACHIANIME_JVM_RUNTIME_DIR:-$ROOT/Resources/JvmRuntime}"
"$OUT/jvm_backend_selftest" "$OUT/fixture.dex"
