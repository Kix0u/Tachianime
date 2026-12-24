#!/bin/sh
# Regenerates Vendor/bjvm/vm/natives_registration.c from the vendored JDK
# native implementations under Vendor/bjvm/natives/share.
set -eu
HERE=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT=$(CDPATH= cd -- "$HERE/../../.." && pwd)
VENDOR="$ROOT/Vendor/bjvm"
FILES=$(find "$VENDOR/natives/share" -name '*.c' | sort | paste -sd' ' -)
python3 "$VENDOR/codegen/scan_native_declarations.py" "$FILES" > "$VENDOR/vm/natives_registration.c"
echo "wrote $VENDOR/vm/natives_registration.c"
