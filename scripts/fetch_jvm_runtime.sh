#!/usr/bin/env bash
# Downloads and verifies the official Java/Kotlin runtime jars embedded by
# Tachianime's bjvm engine. Every artifact is pinned by URL and SHA-256.
#
# Usage:
#   bash scripts/fetch_jvm_runtime.sh [--force] [--verify-only] [OUTPUT_DIR]
#
# OUTPUT_DIR defaults to Resources/JvmRuntime (relative to the repository root)
# and can also be set with JVM_RUNTIME_DIR.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
OUTPUT_DIR="${JVM_RUNTIME_DIR:-${REPO_ROOT}/Resources/JvmRuntime}"
FORCE=0
VERIFY_ONLY=0

usage() {
  cat <<'EOF'
Usage: bash scripts/fetch_jvm_runtime.sh [options] [OUTPUT_DIR]

Options:
  --force         Re-download every artifact even when the local copy is valid.
  --verify-only   Do not download; only verify the files already present.
  -h, --help      Show this help.

Environment:
  JVM_RUNTIME_DIR  Override the output directory (default: Resources/JvmRuntime).
EOF
}

for arg in "$@"; do
  case "$arg" in
    --force) FORCE=1 ;;
    --verify-only) VERIFY_ONLY=1 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "error: unknown option: $arg" >&2; usage >&2; exit 2 ;;
    *)
      if [ "$OUTPUT_DIR" != "${JVM_RUNTIME_DIR:-${REPO_ROOT}/Resources/JvmRuntime}" ]; then
        echo "error: unexpected argument: $arg" >&2
        exit 2
      fi
      OUTPUT_DIR="$arg"
      ;;
  esac
done

# Pinned artifacts: filename|url|sha256|size_bytes|purpose
# The Kotlin/Kotlinx jars come from official Maven Central releases.
# The kotlinx *-core / json base modules are Kotlin multiplatform metadata
# artifacts; the JVM classes live in the matching -jvm artifacts, so both are
# fetched. jdk23.jar is the bootstrap runtime (java.base classes) required by
# the bjvm VM and is pinned to a specific upstream commit of anematode/b-jvm.
ARTIFACTS=(
  "kotlin-stdlib-2.5.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlin/kotlin-stdlib/2.5.0/kotlin-stdlib-2.5.0.jar|6163cdd7e635d01bf9f0329f9b4e7f67bb46454497c235e82d129fee470183a7|1906666|Official Kotlin standard library (JVM)"
  "kotlin-stdlib-jdk8-2.5.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlin/kotlin-stdlib-jdk8/2.5.0/kotlin-stdlib-jdk8-2.5.0.jar|5888f9397d15cae80fb7b94cc7486c434a76b73beae7629b383b1cd0d1f1a30d|944|Kotlin JDK 8 compatibility artifact (empty stub since Kotlin 1.8)"
  "kotlinx-serialization-core-1.13.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlinx/kotlinx-serialization-core/1.13.0/kotlinx-serialization-core-1.13.0.jar|e4d4b24318e2dd6d6fff8bf2a92e93270237438d6ca97d13542cc1bfd1eb7a34|56441|Kotlinx serialization core (Kotlin multiplatform metadata)"
  "kotlinx-serialization-core-jvm-1.13.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlinx/kotlinx-serialization-core-jvm/1.13.0/kotlinx-serialization-core-jvm-1.13.0.jar|db2eb98f585a408970ce726af9dfbaccbdfe5df498ccd9dba9918d208974302d|416403|Kotlinx serialization core (JVM classes)"
  "kotlinx-serialization-json-1.13.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlinx/kotlinx-serialization-json/1.13.0/kotlinx-serialization-json-1.13.0.jar|b40a0d893bb5bbaebbc57f20266cd74951fce088b8ad21c1e819b41973119a7d|49696|Kotlinx serialization JSON (Kotlin multiplatform metadata)"
  "kotlinx-serialization-json-jvm-1.13.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlinx/kotlinx-serialization-json-jvm/1.13.0/kotlinx-serialization-json-jvm-1.13.0.jar|389b0dd9b4b952db889c160a2478b1cbe54680804f5315756108389dbe9df251|300818|Kotlinx serialization JSON (JVM classes)"
  "kotlinx-coroutines-core-1.11.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-core/1.11.0/kotlinx-coroutines-core-1.11.0.jar|04e7737fb15cf5f3aed83a91141a5303a0b2acd886f5bbc35cdbe791ad63dfee|145895|Kotlinx coroutines core (Kotlin multiplatform metadata)"
  "kotlinx-coroutines-core-jvm-1.11.0.jar|https://repo1.maven.org/maven2/org/jetbrains/kotlinx/kotlinx-coroutines-core-jvm/1.11.0/kotlinx-coroutines-core-jvm-1.11.0.jar|d1d75aa01dffbb4d1c520e67e4c4e7f5f6174718e7cb4632412503f2f0e604fa|1577052|Kotlinx coroutines core (JVM classes)"
  "jdk23.jar|https://raw.githubusercontent.com/anematode/b-jvm/3fd56c74656602eb32efefca46f51f074bef6bca/test/jdk23.jar|1c6d9ec10634f3fd23019ab8d63f6e197cd0cc1fdccc5b2fb216faf6ff1424c8|25761120|Bootstrap runtime classes (java.base) for the embedded bjvm VM"
)

sha256_of() {
  local file="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$file" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$file" | awk '{print $1}'
  else
    echo "error: neither sha256sum nor shasum is available" >&2
    return 127
  fi
}

size_of() {
  wc -c < "$1" | tr -d '[:space:]'
}

verify_zip() {
  local file="$1"
  if command -v python3 >/dev/null 2>&1; then
    python3 - "$file" <<'PY'
import sys
import zipfile

path = sys.argv[1]
try:
    with zipfile.ZipFile(path) as archive:
        bad = archive.testzip()
        if bad is not None:
            print(f"corrupt entry in {path}: {bad}", file=sys.stderr)
            sys.exit(1)
        if not archive.namelist():
            print(f"empty archive: {path}", file=sys.stderr)
            sys.exit(1)
except zipfile.BadZipFile as exc:
    print(f"invalid zip {path}: {exc}", file=sys.stderr)
    sys.exit(1)
PY
  elif command -v unzip >/dev/null 2>&1; then
    unzip -tqq "$file" >/dev/null
  else
    echo "error: python3 or unzip is required to validate ZIP artifacts" >&2
    return 127
  fi
}

download() {
  local url="$1" destination="$2"
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL --retry 3 --connect-timeout 20 -o "$destination" "$url"
  elif command -v wget >/dev/null 2>&1; then
    wget -q -O "$destination" "$url"
  else
    echo "error: curl or wget is required to download artifacts" >&2
    return 127
  fi
}

check_file() {
  local file="$1" expected_sha="$2" expected_size="$3"
  [ -f "$file" ] || return 1
  local actual_size actual_sha
  actual_size="$(size_of "$file")"
  [ "$actual_size" = "$expected_size" ] || return 1
  actual_sha="$(sha256_of "$file")"
  [ "$actual_sha" = "$expected_sha" ] || return 1
  return 0
}

mkdir -p "$OUTPUT_DIR"
TMP_FILES=()
cleanup() {
  local tmp
  for tmp in "${TMP_FILES[@]:-}"; do
    if [ -n "$tmp" ]; then
      rm -f "$tmp"
    fi
  done
  return 0
}
trap cleanup EXIT

FETCHED=0
SKIPPED=0
VERIFIED=0
FAILED=0

for entry in "${ARTIFACTS[@]}"; do
  IFS='|' read -r name url sha size purpose <<< "$entry"
  target="${OUTPUT_DIR}/${name}"
  tmp="${target}.tmp.$$"

  if [ "$VERIFY_ONLY" -eq 1 ]; then
    if check_file "$target" "$sha" "$size" && verify_zip "$target"; then
      echo "OK       ${name} (${size} bytes, sha256 verified)"
      VERIFIED=$((VERIFIED + 1))
    else
      echo "MISSING  ${name} (run without --verify-only to download)" >&2
      FAILED=$((FAILED + 1))
    fi
    continue
  fi

  if [ "$FORCE" -eq 0 ] && check_file "$target" "$sha" "$size" && verify_zip "$target" >/dev/null 2>&1; then
    echo "SKIP     ${name} (already verified)"
    SKIPPED=$((SKIPPED + 1))
    continue
  fi

  echo "FETCH    ${name} <- ${url}"
  TMP_FILES+=("$tmp")
  if ! download "$url" "$tmp"; then
    echo "error: download failed for ${name}" >&2
    FAILED=$((FAILED + 1))
    continue
  fi

  actual_size="$(size_of "$tmp")"
  if [ "$actual_size" != "$size" ]; then
    echo "error: size mismatch for ${name}: expected ${size}, got ${actual_size}" >&2
    FAILED=$((FAILED + 1))
    continue
  fi

  actual_sha="$(sha256_of "$tmp")"
  if [ "$actual_sha" != "$sha" ]; then
    echo "error: SHA-256 mismatch for ${name}: expected ${sha}, got ${actual_sha}" >&2
    FAILED=$((FAILED + 1))
    continue
  fi

  if ! verify_zip "$tmp"; then
    echo "error: invalid ZIP archive: ${name}" >&2
    FAILED=$((FAILED + 1))
    continue
  fi

  mv -f "$tmp" "$target"
  echo "OK       ${name} (${size} bytes, sha256 verified)"
  FETCHED=$((FETCHED + 1))
done

# The bundle loader (DalvikVM / DexToClassConverter) requires jdk23.jar, the Kotlin
# standard library and the JVM kotlinx serialization/coroutines artifacts. Fail if any
# of them is absent even when the per-artifact loop did not flag it.
for entry in "${ARTIFACTS[@]}"; do
  IFS='|' read -r name url sha size purpose <<< "$entry"
  if [ ! -f "${OUTPUT_DIR}/${name}" ]; then
    echo "error: required runtime artifact missing after fetch: ${name}" >&2
    FAILED=$((FAILED + 1))
  fi
done

echo
echo "Runtime directory: ${OUTPUT_DIR}"
if [ "$VERIFY_ONLY" -eq 1 ]; then
  echo "Verified: ${VERIFIED}, failed: ${FAILED}"
else
  echo "Fetched: ${FETCHED}, skipped: ${SKIPPED}, failed: ${FAILED}"
fi
echo "Bundle resources: Tachianime.app/JvmRuntime/{jdk23.jar,kotlin-stdlib-*.jar,kotlinx-*-jvm-*.jar}"

if [ "$FAILED" -ne 0 ]; then
  exit 1
fi
