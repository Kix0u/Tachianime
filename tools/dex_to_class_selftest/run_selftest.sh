#!/usr/bin/env bash
# Tachianime — DexToClass self-test.
#
# Builds the fixture DEX, translates it to class files / JARs and checks the
# output. When the vendored bjvm is available it also executes translated
# methods on the real JVM runtime (see run_translated.c).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
HERE="$ROOT/tools/dex_to_class_selftest"
OUT="${TMPDIR:-/tmp}/tachianime-dex-to-class-selftest"
rm -rf "$OUT"
mkdir -p "$OUT"

python3 "$ROOT/tools/dalvik_selftest/make_fixture.py" "$OUT/fixture.dex"

"${CC:-cc}" -std=c11 -O2 -Wall -Wextra -Werror \
    -I "$ROOT/TachianimeKit/Sources/CDalvikVM" \
    "$HERE/selftest.c" "$ROOT/TachianimeKit/Sources/CDalvikVM/DexToClass.c" \
    -o "$OUT/selftest"

"$OUT/selftest" "$OUT/fixture.dex" "$OUT"

python3 "$HERE/dynamic_opcode_test.py"

if [ -x "$OUT/../tachianime-bjvm-selftest/run_bjvm_selftest" ] || [ -f "$ROOT/Vendor/bjvm/bridge/tjvm_bridge.c" ]; then
    echo "-- executing translated classes on bjvm --"
    "$HERE/run_translated.sh" "$OUT/fixture.dex" "$OUT"
fi
