#!/usr/bin/env bash
# Tachianime — builds the vendored bjvm interpreter (interpreter-only, no JIT)
# with the Tachianime bridge and runs real Java and Kotlin .class fixtures.
#
# Requirements: a C compiler supporting C23 extensions (-std=gnu2x: gcc 13+ or
# clang 16+), python3 (native registration scanner is already generated in the
# repo), zlib headers (or network access to build zlib locally), and
# Resources/JvmRuntime/jdk23.jar (or JVM_RUNTIME_DIR).
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
VENDOR="$ROOT/Vendor/bjvm"
BUILD_DIR="${BJVM_BUILD_DIR:-${TMPDIR:-/tmp}/tachianime-bjvm-selftest}"
CC="${CC:-cc}"

mkdir -p "$BUILD_DIR"

# --- zlib ------------------------------------------------------------------
ZLIB_CFLAGS=""
ZLIB_LIBS=""
if printf '#include <zlib.h>\n' | "$CC" -E -x c - >/dev/null 2>&1; then
    ZLIB_LIBS="-lz"
elif [ -n "${ZLIB_DIR:-}" ] && [ -f "$ZLIB_DIR/zlib.h" ]; then
    ZLIB_CFLAGS="-I$ZLIB_DIR"
    ZLIB_LIBS="-L$ZLIB_DIR -lz"
else
    ZLIB_SRC="$BUILD_DIR/zlib-1.3.1"
    if [ ! -f "$ZLIB_SRC/libz.a" ]; then
        echo "bjvm selftest: system zlib headers not found, building zlib 1.3.1 in $ZLIB_SRC"
        if [ ! -d "$ZLIB_SRC" ]; then
            (cd "$BUILD_DIR" && curl -fsSL -o zlib.tar.gz \
                https://github.com/madler/zlib/archive/refs/tags/v1.3.1.tar.gz \
                && tar xzf zlib.tar.gz && rm -f zlib.tar.gz)
        fi
        (cd "$ZLIB_SRC" && for f in *.c; do "$CC" -O2 -fPIC -c "$f" -o "${f%.c}.o"; done && ar rcs libz.a *.o)
    fi
    ZLIB_CFLAGS="-I$ZLIB_SRC"
    ZLIB_LIBS="$ZLIB_SRC/libz.a"
fi

# --- compile bjvm + bridge + selftest --------------------------------------
CFLAGS="-std=gnu2x -g -O1 -fno-omit-frame-pointer -w"
INCLUDES="-I$VENDOR/vm -I$VENDOR/vm/wasm -I$VENDOR/vendor -I$VENDOR/bridge"
OBJ_DIR="$BUILD_DIR/obj"
mkdir -p "$OBJ_DIR"
SRC="$BUILD_DIR/bjvm-selftest-sources.txt"
{
    find "$VENDOR/vm" -maxdepth 1 -name '*.c' | sort
    find "$VENDOR/vm/wasm" -name '*.c' | sort
    find "$VENDOR/natives/share" -name '*.c' | sort
    echo "$VENDOR/vendor/stb_ds.c"
    echo "$VENDOR/bridge/tjvm_bridge.c"
} > "$SRC"

echo "bjvm selftest: compiling $(wc -l < "$SRC" | tr -d ' ') bjvm/bridge C files"
while IFS= read -r src; do
    obj="$OBJ_DIR/$(printf '%s' "$src" | sed 's|/|_|g; s|\.c$|.o|')"
    if [ ! -f "$obj" ] || [ "$src" -nt "$obj" ]; then
        # shellcheck disable=SC2086
        "$CC" $CFLAGS $INCLUDES $ZLIB_CFLAGS -c "$src" -o "$obj"
    fi
done < "$SRC"

# shellcheck disable=SC2086
"$CC" $CFLAGS $INCLUDES $ZLIB_CFLAGS -c "$HERE/run_bjvm_selftest.c" -o "$OBJ_DIR/run_bjvm_selftest.o"
# shellcheck disable=SC2086
"$CC" $CFLAGS $INCLUDES $ZLIB_CFLAGS -c "$HERE/bridge_probe.c" -o "$OBJ_DIR/bridge_probe.o"
# shellcheck disable=SC2086
"$CC" -o "$BUILD_DIR/run_bjvm_selftest" $(find "$OBJ_DIR" -name '*.o' ! -name 'bridge_probe.o' | sort) $ZLIB_LIBS -lm -lpthread
# shellcheck disable=SC2086
"$CC" -o "$BUILD_DIR/bridge_probe" $(find "$OBJ_DIR" -name '*.o' ! -name 'run_bjvm_selftest.o' | sort) $ZLIB_LIBS -lm -lpthread

# --- locate runtime classes and Kotlin stdlib ------------------------------
JVM_RUNTIME_DIR="${JVM_RUNTIME_DIR:-$ROOT/Resources/JvmRuntime}"
JDK_JAR=""
for candidate in \
    "$JVM_RUNTIME_DIR/jdk23.jar" \
    "/tmp/bjvm-probe/test/jdk23.jar" \
    "$BUILD_DIR/jdk23.jar"; do
    if [ -f "$candidate" ]; then
        JDK_JAR="$candidate"
        break
    fi
done
if [ -z "$JDK_JAR" ]; then
    echo "bjvm selftest: downloading jdk23.jar runtime classes into $BUILD_DIR"
    curl -fsSL -o "$BUILD_DIR/jdk23.jar" \
        https://raw.githubusercontent.com/anematode/b-jvm/3fd56c74656602eb32efefca46f51f074bef6bca/test/jdk23.jar
    JDK_JAR="$BUILD_DIR/jdk23.jar"
fi

KOTLIN_JAR="${KOTLIN_STDLIB_JAR:-}"
if [ -z "$KOTLIN_JAR" ]; then
    for candidate in \
        "$JVM_RUNTIME_DIR"/kotlin-stdlib-*.jar \
        /tmp/jvmrt/kotlin-stdlib-2.1.0.jar; do
        if [ -f "$candidate" ]; then
            KOTLIN_JAR="$candidate"
            break
        fi
    done
fi

FIXTURES="$HERE/fixtures"
BIN="$BUILD_DIR/run_bjvm_selftest"
status=0

# bjvm upstream expects the runtime classes as "./jdk23.jar" from the directory
# that contains the jar (its module bootstrap probes the working directory).
JDK_DIR=$(cd "$(dirname "$JDK_JAR")" && pwd)
JDK_ARG="./$(basename "$JDK_JAR")"
if [ -n "$KOTLIN_JAR" ]; then
    KOTLIN_JAR="$(cd "$(dirname "$KOTLIN_JAR")" && pwd)/$(basename "$KOTLIN_JAR")"
fi

# --- bridge probe (class definition, natives, fields, arrays) ----------------
echo "bjvm selftest: running bridge probe (TjvmProbe.class)"
PROBE_OUT=$(cd "$JDK_DIR" && "$BUILD_DIR/bridge_probe" "$JDK_ARG" "$FIXTURES/TjvmProbe.class" 2>&1) || status=1
printf '%s\n' "$PROBE_OUT"
if ! printf '%s' "$PROBE_OUT" | grep -q "BRIDGE_PROBE_OK"; then
    echo "bjvm selftest: FAIL — bridge probe failed" >&2
    status=1
fi

# --- Java fixture -----------------------------------------------------------
echo "bjvm selftest: running Java fixture Main (jdk23.jar runtime)"
JAVA_OUT=$(cd "$JDK_DIR" && "$BIN" "$JDK_ARG" "$FIXTURES" Main 2>&1) || status=1
printf '%s\n' "$JAVA_OUT"
if ! printf '%s' "$JAVA_OUT" | grep -q "Hey :)"; then
    echo "bjvm selftest: FAIL — Java fixture did not print expected output" >&2
    status=1
fi

# --- Kotlin fixture ---------------------------------------------------------
if [ -n "$KOTLIN_JAR" ] && [ -f "$KOTLIN_JAR" ]; then
    echo "bjvm selftest: running Kotlin fixture HelloKt (kotlin-stdlib: $(basename "$KOTLIN_JAR"))"
    KOTLIN_OUT=$(cd "$JDK_DIR" && "$BIN" "$JDK_ARG" "$FIXTURES:$KOTLIN_JAR" HelloKt 2>&1) || status=1
    printf '%s\n' "$KOTLIN_OUT"
    if ! printf '%s' "$KOTLIN_OUT" | grep -q "Hello from Kotlin!"; then
        echo "bjvm selftest: FAIL — Kotlin fixture did not print expected output" >&2
        status=1
    fi
else
    echo "bjvm selftest: SKIP Kotlin fixture (kotlin-stdlib jar not found; run scripts/fetch_jvm_runtime.sh)"
fi

if [ "$status" -ne 0 ]; then
    echo "bjvm selftest: FAILED" >&2
    exit 1
fi
echo "bjvm selftest: OK"
