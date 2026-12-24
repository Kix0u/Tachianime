#!/usr/bin/env bash
# Verifies that a built Tachianime.app embeds the JVM runtime JARs fetched by
# scripts/fetch_jvm_runtime.sh. bjvm loads these files from Bundle.main/JvmRuntime
# together with the translated extension JAR cached in Application Support.
#
# Usage: bash scripts/verify_jvm_runtime_bundle.sh [path/to/Tachianime.app]
set -euo pipefail

APP_PATH="${1:-build/Build/Products/Release-iphoneos/Tachianime.app}"
RUNTIME_DIR="${APP_PATH}/JvmRuntime"

if [ ! -d "${APP_PATH}" ]; then
  echo "error: application bundle not found: ${APP_PATH}" >&2
  exit 1
fi
if [ ! -d "${RUNTIME_DIR}" ]; then
  echo "error: JvmRuntime folder missing from app bundle: ${RUNTIME_DIR}" >&2
  exit 1
fi

check_file() {
  local name="$1"
  if [ ! -f "${RUNTIME_DIR}/${name}" ]; then
    echo "error: missing bundled runtime artifact: ${RUNTIME_DIR}/${name}" >&2
    exit 1
  fi
  echo "OK       ${name} ($(wc -c < "${RUNTIME_DIR}/${name}" | tr -d '[:space:]') bytes)"
}

check_glob() {
  local label="$1" pattern="$2"
  local matches=()
  shopt -s nullglob
  matches=("${RUNTIME_DIR}"/${pattern})
  shopt -u nullglob
  if [ "${#matches[@]}" -eq 0 ]; then
    echo "error: missing bundled runtime artifact matching ${RUNTIME_DIR}/${pattern}" >&2
    exit 1
  fi
  local file
  for file in "${matches[@]}"; do
    echo "OK       $(basename "${file}") ($(wc -c < "${file}" | tr -d '[:space:]') bytes)"
  done
}

# jdk23.jar is the bootstrap runtime; the Kotlin stdlib and the JVM kotlinx jars
# provide the classes used by real extensions at class initialization time.
check_file "jdk23.jar"
check_glob "kotlin-stdlib" 'kotlin-stdlib-*.jar'
check_glob "kotlinx-serialization-json-jvm" 'kotlinx-serialization-json-jvm-*.jar'
check_glob "kotlinx-serialization-core-jvm" 'kotlinx-serialization-core-jvm-*.jar'
check_glob "kotlinx-coroutines-core-jvm" 'kotlinx-coroutines-core-jvm-*.jar'

echo "JVM runtime bundle verified: ${RUNTIME_DIR}"
