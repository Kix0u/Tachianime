# Vendored bjvm (Bovine JVM) — provenance and integration notes

This directory contains a vendored copy of **bjvm**, the pure-C JVM
interpreter from the open-source project **Bovine JVM** (`anematode/b-jvm`).

- Upstream repository: <https://github.com/anematode/b-jvm>
- Upstream commit: `3fd56c74656602eb32efefca46f51f074bef6bca`
- License: MIT (see `LICENSE`)
- The repository URL originally requested for this project
  (`https://github.com/blob42/bjvm.git`) returns HTTP 404 / is not publicly
  clonable. `anematode/b-jvm` is the real public project that provides the
  `bjvm_*` C API and `register_native` entry point referenced by Tachianime,
  so it is the upstream used here.

## What is vendored

- `vm/` — interpreter and runtime sources (all `.c` / `.h`, plus `vm/wasm/`).
- `natives/share/` — JDK native method implementations (52 files).
- `vendor/` — `stb_ds` dynamic array / hash table library.
- `codegen/scan_native_declarations.py` — generator for the native table.
- `bridge/` — Tachianime C bridge (`tjvm_bridge.h`, `tjvm_bridge.c`).
- `scripts/regenerate_natives.sh` — regenerates `vm/natives_registration.c`.

Generated files kept in-tree so the app build does not need CMake:

- `vm/config.h` — static configuration (Apple and Linux byte-swap macros,
  `DCHECKS_ENABLED 0`, `DTRACE_ENABLED 0`).
- `vm/natives_registration.c` — generated table of JDK natives.
- `vm/interpreter_only.c` — JIT stubs (see below).

Upstream test suites, `test/` fixtures, `build/`, `js/`, `codegen/` (except the
scanner), `.idea/`, and `vm/bin/` (Emscripten-only CLI) are not vendored.

## Interpreter-only / iOS arm64 compatibility (no JIT, no W^X pages)

- `vm/dumb_jit.c` (WebAssembly code generator) and `vm/jit_allocator.c`
  (macOS `mmap(PROT_WRITE | PROT_EXEC | MAP_JIT)` arena) are **excluded** from
  the vendored tree. `vm/interpreter_only.c` provides no-op/`NULL` stubs for
  `dumb_jit_compile`, `free_dumb_jit_result` and `initialize_jit_arena`.
- Upstream already short-circuits its JIT entry point (`attempt_jit` returns
  immediately in this commit); the vendored build never emits or maps
  executable memory. The only `mmap` call left in the compiled sources is
  `PROT_READ` for JAR mapping in `vm/classpath.c`.
- No Emscripten, no `pthread_jit_write_with_callback_np`, no `MAP_JIT`.

## Local source changes (complete list)

1. `vm/bjvm.c`: `HANDLES_CAPACITY` raised from `200` to `131072` in both
   `create_main_thread` and `create_vm_thread`. Tachianime keeps object handles
   alive for the lifetime of an extension session; the upstream table cannot
   grow and aborts at 200 live handles.
2. `vm/dumb_jit.c` and `vm/jit_allocator.c` removed; `vm/interpreter_only.c`
   added (see above).
3. `vm/config.h`, `vm/natives_registration.c` generated for the vendored build.
4. `vm/bin/` (Emscripten entrypoint) removed.
5. `bridge/` added: `tjvm_bridge.h` / `tjvm_bridge.c` (Tachianime C API).

No other upstream source file is modified.

## Build notes

- Compiler: requires C23 extensions (`-std=gnu2x` with gcc 13+ / clang 16+),
  because upstream uses `nullptr`, `constexpr`, `auto`, `[[clang::musttail]]`
  and GNU `asm`. The bridge header itself is plain C99/C11.
- Link: `-lm -lpthread` and zlib (`-lz` on Apple/Linux, or a static `libz.a`).
- On Linux with gcc 13, `-g -O1 -fno-omit-frame-pointer` is used in
  `tools/bjvm_selftest/build_and_run.sh`.
- For Xcode (iOS), compile the files in `vm/`, `vm/wasm/`, `natives/share/`,
  `vendor/`, and `bridge/` into a static library target with
  `GCC_C_LANGUAGE_STANDARD = gnu2x`, header search paths to `vm`, `vm/wasm`,
  `vendor` and `bridge`, and link `libz.tbd`.

The Linux self-test (`tools/bjvm_selftest/build_and_run.sh`) boots this VM
through the bridge and runs:

- `TjvmProbe.class` (class definition, bytecode, native trampoline, fields,
  arrays, strings, handles),
- `Main.class` (real javac output),
- `HelloKt.class` (real Kotlin class) with the official `kotlin-stdlib` jar
  from Maven Central.

Note: upstream's `System.initPhase2` prints an `InternalError: Unable to
detect the run-time image` notice on stderr when the working directory does not
contain the upstream `jdk23/` runtime-image directory; execution continues
normally with `jdk23.jar` on the classpath.
