# JVM Runtime (Resources/JvmRuntime)

This directory holds the official Java/Kotlin runtime jars used by Tachianime's
embedded C JVM engine (`Vendor/bjvm`, the Bovine JVM by anematode). The jars are
downloaded on demand and are never committed to git (`*.jar` is ignored); the
pinned versions, URLs and SHA-256 checksums live in `manifest.json` and in
`scripts/fetch_jvm_runtime.sh`.

## Contents

| Artifact | Role |
| --- | --- |
| `kotlin-stdlib-2.5.0.jar` | Official Kotlin standard library (`kotlin.*`, `Function0..22`, `Lazy`, `Intrinsics`, collections, regex, reflection helpers) |
| `kotlin-stdlib-jdk8-2.5.0.jar` | Official Kotlin JDK 8 compatibility artifact (empty stub since Kotlin 1.8; kept for dependencies that declare it) |
| `kotlinx-serialization-core-1.13.0.jar` | Multiplatform metadata module of kotlinx.serialization core |
| `kotlinx-serialization-core-jvm-1.13.0.jar` | JVM classes of kotlinx.serialization core (`kotlinx.serialization.*`) |
| `kotlinx-serialization-json-1.13.0.jar` | Multiplatform metadata module of kotlinx.serialization JSON |
| `kotlinx-serialization-json-jvm-1.13.0.jar` | JVM classes of kotlinx.serialization JSON (`kotlinx.serialization.json.*`) |
| `kotlinx-coroutines-core-1.11.0.jar` | Multiplatform metadata module of kotlinx.coroutines core |
| `kotlinx-coroutines-core-jvm-1.11.0.jar` | JVM classes of kotlinx.coroutines core (`kotlinx.coroutines.*`) |
| `jdk23.jar` | Bootstrap runtime (`java.base` classes) that the embedded `bjvm` VM needs to start; pinned to upstream commit `3fd56c74656602eb32efefca46f51f074bef6bca` of `anematode/b-jvm` |

The `kotlinx-*` base artifacts are Kotlin multiplatform metadata jars (no JVM
`.class` files), so the script also fetches the matching `-jvm` artifacts that
contain the real classes.

## Download / verify

From the repository root:

```bash
bash scripts/fetch_jvm_runtime.sh              # download missing artifacts and verify them
bash scripts/fetch_jvm_runtime.sh --verify-only # only verify files already present
bash scripts/fetch_jvm_runtime.sh --force      # re-download everything
```

The output directory defaults to `Resources/JvmRuntime` and can be changed with
`JVM_RUNTIME_DIR=/path` or by passing an output directory as the last argument.

For each artifact the script:

1. downloads to a temporary file (`curl`, fallback `wget`);
2. checks the exact byte size and SHA-256 (`sha256sum` or macOS `shasum -a 256`);
3. validates the ZIP structure with `python3` (`zipfile.testzip()`), fallback `unzip -t`;
4. moves the file into place atomically and skips it when the local copy is already valid.

All Maven artifacts come from Maven Central (`https://repo1.maven.org/maven2/`).
The iOS CI workflow (`.github/workflows/build-ios.yml`) runs this script before
building the app, and the C self-test of `bjvm` uses `jdk23.jar` and
`kotlin-stdlib-2.5.0.jar` from this directory.

## iOS application bundle

`project.yml` adds `Resources/JvmRuntime` to the `Tachianime` application target
as a folder reference (`type: folder`, `buildPhase: resources`). Xcode therefore
copies the whole directory verbatim into the built product:

```
Tachianime.app/JvmRuntime/
  jdk23.jar
  kotlin-stdlib-2.5.0.jar
  kotlin-stdlib-jdk8-2.5.0.jar
  kotlinx-serialization-core-jvm-1.13.0.jar
  kotlinx-serialization-json-jvm-1.13.0.jar
  kotlinx-coroutines-core-jvm-1.11.0.jar
  ...
```

`DalvikVM` resolves this directory through `DexToClassConverter.runtimeDirectory()`
(`Bundle.main/JvmRuntime`) and passes it to `dv_vm_set_runtime_dir`. The C runtime
builds the bjvm classpath from every `.jar` in that directory (except `jdk23.jar`,
which is handed to bjvm as the bootstrap runtime) and appends the translated
extension JAR cached in `Application Support/Tachianime/Extensions/<id>/`.

Because the JARs are gitignored, run `bash scripts/fetch_jvm_runtime.sh` before
`xcodegen generate` and before any Xcode build. After building the app, verify the
bundle with `bash scripts/verify_jvm_runtime_bundle.sh <path/to/Tachianime.app>`.
A missing `kotlin-stdlib-*.jar` (or `kotlinx-*-jvm-*.jar`) in the bundle makes
classes such as `ExtensionGenerated` fail during class initialization with a
generic `Allocation impossible` error from the JVM.
